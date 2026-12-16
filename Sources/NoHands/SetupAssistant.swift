import AppKit
import NoHandsCore
import NoHandsMac
import SwiftUI

/// User-defaults keys the assistant shares with the app delegate (macOS defaults, not `config.json`).
enum SetupDefaults {
    /// Set when the assistant is finished; after that it opens only from the menu.
    static let completed = "setupCompleted"
    /// The page a freshly moved copy opens on.
    static let resumeStep = "setupResumeStep"
    /// The disk image a freshly moved copy ejects once the old instance has quit.
    static let ejectVolume = "setupEjectVolume"
}

/// What the assistant asks of the app. Each closure runs on the main actor.
@MainActor
struct SetupHooks {
    /// The config in effect, for the model name, the Ollama URL and a Claude check.
    var config: () -> AppConfig
    /// Saves the key to config.json and applies it. Throws `ConfigFile.SaveError`.
    var saveClaudeKey: (String) throws -> Void
    /// Saves and applies the model choice.
    var chooseBackend: (BackendChoice) -> Void
    /// The Ready page came up (true) or was left with Go Back (false): its try-it commands are listened for.
    var tryCommands: (Bool) -> Void
    /// Waits for the speech model the app started downloading when the assistant opened; false if it failed.
    var speechReady: () async -> Bool
    /// The Ready page's Start button.
    var finish: (_ startAtLogin: Bool) -> Void
}

private let brand = Color(red: 5 / 255, green: 150 / 255, blue: 105 / 255)

// MARK: - model

@MainActor
final class SetupModel: ObservableObject {
    enum Brain: Equatable { case claude, local, skip }

    /// A piece of work on a page: what it is doing and how far along (nil while unknown), or how it ended.
    enum Work: Equatable {
        case idle
        case running(String, Double?)
        case done(String)
        case failed(String)

        var isRunning: Bool { if case .running = self { true } else { false } }
        var isDone: Bool { if case .done = self { true } else { false } }
    }

    let location = AppMover.location
    let steps: [SetupStep]
    @Published var step: SetupStep {
        didSet { if (step == .ready) != (oldValue == .ready) { hooks.tryCommands(step == .ready) } }
    }
    /// The Ready page's try-it commands heard and run so far.
    @Published var tried: Set<SetupTryIt> = []
    @Published var mic = Permissions.microphoneStatus()
    @Published var accessibility = Permissions.accessibilityGranted(prompt: false)
    @Published var screenRecording = Permissions.screenRecordingGranted()
    @Published var brain: Brain?
    @Published var claudeKey = ""
    @Published var claude: Work = .idle
    @Published var local: Work = .idle
    @Published var move: Work = .idle
    @Published var speech: Work = .running("Getting the speech engine ready…", nil)
    @Published var startAtLogin = true

    let hooks: SetupHooks
    private var timer: Timer?
    private var localTask: Task<Void, Never>?

    /// The model outlives its window (the controller keeps it), so a download started in one showing is still the one
    /// shown, and the only one running, when the assistant is opened again.
    init(start: SetupStep?, hooks: SetupHooks) {
        self.hooks = hooks
        let steps = SetupFlow.steps(location: AppMover.location)
        self.steps = steps
        step = .welcome
        if ClaudeHandoff.taskConfig(hooks.config()) != nil {
            brain = .claude
            claude = .done("Claude is already set up.")
        }
        open(at: start)
    }

    /// Starts a showing: the page, the permission poll and, unless it is already ready, the speech model wait.
    func open(at start: SetupStep?) {
        step = start.flatMap { steps.contains($0) ? $0 : nil } ?? .welcome
        pollPermissions()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPermissions() }
        }
        guard !speech.isDone, !waitingForSpeech else { return }
        waitingForSpeech = true
        speech = .running("Getting the speech engine ready…", nil)
        Task { [weak self] in
            guard let self else { return }
            let ready = await hooks.speechReady()
            waitingForSpeech = false
            speech = ready ? .done("Speech engine ready")
                : .failed("Couldn't download the speech engine. Check the internet connection; NoHands tries again when it starts.")
        }
    }

    private var waitingForSpeech = false

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func pollPermissions() {
        mic = Permissions.microphoneStatus()
        accessibility = Permissions.accessibilityGranted(prompt: false)
        screenRecording = Permissions.screenRecordingGranted()
    }

    // MARK: navigation

    var index: Int { steps.firstIndex(of: step) ?? 0 }

    var canGoBack: Bool { index > 0 && step != .move }

    var canContinue: Bool {
        guard SetupFlow.canContinue(from: step, micGranted: mic == .granted, accessibilityGranted: accessibility) else { return false }
        switch step {
        case .move: return !move.isRunning
        case .brain: return brain == .skip || claude.isDone || local.isRunning || local.isDone
        default: return true
        }
    }

    var continueTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .move: "Move to Applications"
        case .ready: "Start Using NoHands"
        default: "Continue"
        }
    }

    func goBack() { if canGoBack { step = steps[index - 1] } }

    func goForward() {
        switch step {
        case .move: moveToApplications()
        case .ready: stop(); hooks.finish(startAtLogin)
        default: if index + 1 < steps.count { step = steps[index + 1] }
        }
    }

    func skipMove() { step = steps[index + 1] }

    /// A grammar command ran: one of the Ready page's try-it commands ticks its row there.
    func commandRan(_ actions: [Action]) {
        if step == .ready, let row = SetupTryIt.row(for: actions) { tried.insert(row) }
    }

    // MARK: install

    private func moveToApplications() {
        move = .running("Moving NoHands to Applications…", nil)
        Task {
            do {
                let copy = try await Task.detached { try AppMover.installCopy() }.value
                let defaults = UserDefaults.standard
                defaults.set(SetupStep.permissions.rawValue, forKey: SetupDefaults.resumeStep)
                if let volume = AppMover.diskImageVolume { defaults.set(volume, forKey: SetupDefaults.ejectVolume) }
                try await AppMover.relaunch(copy)
            } catch {
                UserDefaults.standard.removeObject(forKey: SetupDefaults.resumeStep)
                UserDefaults.standard.removeObject(forKey: SetupDefaults.ejectVolume)
                move = .failed("Couldn't move NoHands. Drag it into your Applications folder in Finder, then open it from there.")
            }
        }
    }

    // MARK: permissions

    func allowMicrophone() {
        if mic == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        Task {
            _ = await Permissions.requestMicrophone()
            pollPermissions()
        }
    }

    func allowAccessibility() {
        // Adds NoHands to the list (switched off) so the user only has to turn it on.
        _ = Permissions.accessibilityGranted(prompt: true)
        Permissions.openAccessibilitySettings()
    }

    func allowScreenRecording() {
        if !Permissions.requestScreenRecording() { Permissions.openScreenRecordingSettings() }
    }

    // MARK: smart commands

    var localModelName: String { hooks.config().resolvedLocalModel }

    var localDownloadText: String {
        let gb = LocalModelMenu.approxDownloadGB(model: localModelName)
        return OllamaClient.installedAppURL() == nil ? "about \(gb) GB plus Ollama (0.3 GB)" : "about \(gb) GB"
    }

    func checkClaudeKey() {
        guard let key = ClaudeKeyEntry.normalized(claudeKey) else {
            claude = .failed("Paste your API key first.")
            return
        }
        claude = .running("Checking your key…", nil)
        var config = hooks.config()
        config.anthropicAPIKey = key
        let check = ClaudeConnectionCheck(config: config)
        let ollama = OllamaClient(config: config), localName = config.resolvedLocalModel
        Task {
            let result = await check.run()
            guard result.kind == .connected else {
                claude = .failed(Self.claudeFailure(result.kind))
                return
            }
            do {
                try hooks.saveClaudeKey(key)
                // The local model downloading here, or already on this Mac, makes the key local first, then Claude.
                var localModel = local.isRunning || local.isDone
                if !localModel { localModel = await ollama.status(model: localName) == .ready }
                let choice = BackendChoice.setup(key: true, localModel: localModel, pickedLocal: false) ?? .claude
                hooks.chooseBackend(choice)
                claudeKey = ""
                claude = .done(Self.connectedLine(choice))
            } catch {
                claude = .failed("The key works, but NoHands couldn't save it. Check the folder ~/.config/nohands.")
            }
        }
    }

    private static func connectedLine(_ choice: BackendChoice) -> String {
        choice == .auto ? "Connected. Requests use the local model first, then Claude." : "Connected. Claude is ready."
    }

    private static func claudeFailure(_ kind: ClaudeCheckKind) -> String {
        switch kind {
        case .keyRejected: "Anthropic didn't accept that key. Copy it again and paste it here."
        case .noNetwork: "No internet connection. Connect and try again."
        case .timedOut: "Claude took too long to answer. Try again."
        case .rateLimited: "Anthropic is busy right now. Try again in a minute."
        case .modelNotFound: "This key can't use the Claude model NoHands asks for. Check the key's workspace."
        case .unavailable(let code): "Claude isn't available right now (error \(code)). Try again later."
        case .requestRejected, .noKey, .connected: "Claude didn't accept the request. Try again."
        }
    }

    func setUpLocalModel() {
        guard localTask == nil else { return }
        let config = hooks.config()
        let model = config.resolvedLocalModel
        let client = OllamaClient(config: config)
        local = .running("Checking for Ollama…", nil)
        localTask = Task {
            defer { localTask = nil }
            do {
                // An OpenAI-compatible server (NH-389): nothing to install or download, only a check.
                if config.localAPI == .openai, await client.status(model: model) != .ready {
                    local = .failed("Start your local model server and load \(model) in it, then try again.")
                    return
                }
                if await client.status(model: model) == .notRunning {
                    let app: URL
                    if let installed = OllamaClient.installedAppURL() {
                        app = installed
                    } else {
                        local = .running("Downloading Ollama…", nil)
                        app = try await OllamaInstaller.install { [weak self] p in
                            Task { @MainActor in self?.local = .running("Downloading Ollama…", p) }
                        }
                    }
                    local = .running("Starting Ollama…", nil)
                    try await OllamaInstaller.launch(app)
                    var status = LocalModelStatus.notRunning
                    for _ in 0..<60 where status == .notRunning {
                        try await Task.sleep(for: .seconds(1))
                        status = await client.status(model: model)
                    }
                    guard status != .notRunning else {
                        local = .failed("Ollama didn't start. Open Ollama from Applications, then try again.")
                        return
                    }
                }
                if await client.status(model: model) != .ready {
                    local = .running("Downloading the model…", nil)
                    try await client.pull(model: model) { [weak self] p in
                        Task { @MainActor in
                            guard let self, case .running(_, let shown) = self.local else { return }
                            // The pull stream sends many lines a second: redraw only when the whole percent changes.
                            let percent = { (f: Double?) in f.map { Int($0 * 100) } }
                            guard percent(shown) != percent(p) else { return }
                            self.local = .running("Downloading the model…", p)
                        }
                    }
                }
                // With a Claude key, local first and then Claude, unless "On this Mac" is the card picked.
                let choice = BackendChoice.setup(key: claude.isDone, localModel: true, pickedLocal: brain == .local) ?? .local
                hooks.chooseBackend(choice)
                if choice == .auto { claude = .done(Self.connectedLine(choice)) }
                local = .done("The local model is ready.")
            } catch OllamaInstaller.Failure.signature {
                local = .failed("The Ollama download didn't pass its security check, so it wasn't installed.")
            } catch OllamaInstaller.Failure.download {
                local = .failed("Couldn't download Ollama. Check the internet connection and try again.")
            } catch is OllamaInstaller.Failure {
                local = .failed("Couldn't install Ollama. Install it from ollama.com, then try again.")
            } catch {
                local = .failed("The download stopped. Check the internet connection and try again.")
            }
        }
    }
}

// MARK: - window

@MainActor
final class SetupAssistantController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: SetupModel?
    var onClose: (() -> Void)?

    var isOpen: Bool { window != nil }

    func show(start: SetupStep?, hooks: SetupHooks) {
        if window == nil {
            let model: SetupModel
            if let kept = self.model {
                model = kept
                model.open(at: start)
            } else {
                model = SetupModel(start: start, hooks: hooks)
            }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "NoHands Setup"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SetupView(model: model))
            window.delegate = self
            window.center()
            self.window = window
            self.model = model
        }
        // A Dock icon while the assistant is open, so it can be found again behind other windows.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func commandRan(_ actions: [Action]) { if window != nil { model?.commandRan(actions) } }

    func windowWillClose(_ notification: Notification) {
        model?.stop()
        window = nil
        NSApp.setActivationPolicy(.accessory)
        onClose?()
    }
}

// MARK: - views

private struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    page
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 40)
                        .padding(.top, 44)
                        .padding(.bottom, 24)
                }
                Divider()
                HStack {
                    if model.step == .move {
                        Button("Not Now") { model.skipMove() }.disabled(model.move.isRunning)
                    }
                    Spacer()
                    if model.canGoBack { Button("Go Back") { model.goBack() } }
                    Button(model.continueTitle) { model.goForward() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canContinue)
                }
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
        }
        .frame(width: 780, height: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(brand)
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .welcome: WelcomePage()
        case .move: MovePage(model: model)
        case .permissions: PermissionsPage(model: model)
        case .brain: BrainPage(model: model)
        case .ready: ReadyPage(model: model)
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .padding(.bottom, 10)
            Text("NoHands").font(.title2.weight(.semibold))
            Text("Setup").foregroundStyle(.secondary)
                .padding(.bottom, 28)
            ForEach(Array(model.steps.enumerated()), id: \.element) { i, step in
                HStack(spacing: 10) {
                    marker(i)
                    Text(step.title)
                        .fontWeight(step == model.step ? .semibold : .regular)
                        .foregroundStyle(i > model.index ? .secondary : .primary)
                }
                .padding(.vertical, 7)
            }
            Spacer()
        }
        .padding(.horizontal, 26)
        .padding(.top, 48)
        .frame(width: 210, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(brand.opacity(0.07))
    }

    @ViewBuilder private func marker(_ i: Int) -> some View {
        if i < model.index {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(brand)
        } else if i == model.index {
            Image(systemName: "circle.inset.filled").foregroundStyle(brand)
        } else {
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}

private struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 26, weight: .bold))
            Text(subtitle).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 24)
    }
}

private struct Feature: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .foregroundStyle(brand)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct WelcomePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Welcome to NoHands",
                       subtitle: "Use your Mac with your voice: open apps, click buttons, type and get things done without the keyboard or mouse.")
            Feature(symbol: "mic.fill", title: "Talk to your Mac", detail: "Say “open Safari”, “scroll down” or “click Reply”.")
            Feature(symbol: "text.cursor", title: "Type by speaking", detail: "Say “start dictating” and talk. Your words appear in any app.")
            Feature(symbol: "lock.shield.fill", title: "Private by design",
                    detail: "Your speech is recognized on this Mac. The audio never leaves it.")
            Text("Setup takes about two minutes.").foregroundStyle(.secondary).padding(.top, 8)
        }
    }
}

private struct StatusLine: View {
    let work: SetupModel.Work

    var body: some View {
        switch work {
        case .idle: EmptyView()
        case .running(let text, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                if let fraction {
                    ProgressView(value: fraction)
                    Text("\(text) \(Int((fraction * 100).rounded()))%").foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).foregroundStyle(.secondary) }
                }
            }
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(brand)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MovePage: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Move NoHands to Applications",
                       subtitle: model.location == .elsewhere
                           ? "NoHands is running from outside your Applications folder."
                           : "NoHands is running from the download.")
            Feature(symbol: "folder.fill", title: "Why move it?",
                    detail: "macOS remembers the permissions you give NoHands only when it lives in Applications. Otherwise it asks again every time.")
            Feature(symbol: "arrow.clockwise", title: "What happens",
                    detail: "NoHands copies itself into Applications and reopens from there. Setup carries on where you left off.")
            StatusLine(work: model.move)
        }
    }
}

private struct PermissionRow: View {
    let symbol: String
    let title: String
    let detail: String
    let granted: Bool
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(granted ? brand : Color.gray.opacity(0.55)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(brand).fontWeight(.medium)
            } else {
                Button(button, action: action)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}

private struct PermissionsPage: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "Give NoHands permission",
                       subtitle: "macOS asks you to allow each of these. NoHands needs the first two to work.")
            PermissionRow(symbol: "mic.fill", title: "Microphone", detail: "So NoHands can hear you.",
                          granted: model.mic == .granted, button: model.mic == .denied ? "Open Settings" : "Allow",
                          action: model.allowMicrophone)
            PermissionRow(symbol: "accessibility", title: "Accessibility",
                          detail: "So NoHands can click, type and scroll for you. In System Settings, turn on the switch next to NoHands.",
                          granted: model.accessibility, button: "Open Settings", action: model.allowAccessibility)
            PermissionRow(symbol: "rectangle.dashed.badge.record", title: "Screen Recording (optional)",
                          detail: "Lets Claude see the window it's working in during longer tasks. Applies after NoHands restarts.",
                          granted: model.screenRecording, button: "Allow", action: model.allowScreenRecording)
            if !model.accessibility {
                Text("Can't find NoHands in the list? Click +, choose NoHands in Applications, then turn it on.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            }
            Text("Later, the first time you ask for something that needs it, macOS asks once more: Contacts to find a person, Calendars and Reminders, and control of Messages, Mail or Notes. Say no and only that request stops.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }
}

private struct BrainCard<Detail: View>: View {
    let title: String
    let badge: String?
    let detail: String
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let expanded: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? brand : .secondary)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.headline)
                        if let badge {
                            Text(badge).font(.caption.weight(.semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(brand))
                        }
                    }
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if selected { expanded().padding(.leading, 28) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? brand.opacity(0.08) : Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? brand : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
    }
}

private struct BrainPage: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeader(title: "Smart commands",
                       subtitle: "Commands like “open Safari” work right away. For requests like “reply to Sam's last email”, NoHands uses an AI model.")
            BrainCard(title: "Claude", badge: "Best results",
                      detail: "Fast and handles multi-step tasks. Needs an Anthropic API key; Anthropic charges for what you use.",
                      selected: model.brain == .claude, select: { model.brain = .claude }) {
                VStack(alignment: .leading, spacing: 10) {
                    if !model.claude.isDone {
                        HStack {
                            SecureField("Paste your API key (sk-ant-…)", text: $model.claudeKey)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(model.checkClaudeKey)
                            Button("Check and Save", action: model.checkClaudeKey).disabled(model.claude.isRunning)
                        }
                        Link("Get a key from the Anthropic Console",
                             destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                            .font(.callout)
                    }
                    StatusLine(work: model.claude)
                }
            }
            BrainCard(title: "On this Mac", badge: nil,
                      detail: "Free, and your requests stay on your Mac. Does one thing per request, like writing a message or adding a reminder, but not longer tasks in an app. Downloads \(model.localDownloadText).",
                      selected: model.brain == .local, select: { model.brain = .local }) {
                VStack(alignment: .leading, spacing: 10) {
                    if model.local == .idle || isFailed(model.local) {
                        Button(model.local == .idle ? "Download and Set Up" : "Try Again", action: model.setUpLocalModel)
                    }
                    StatusLine(work: model.local)
                    if model.local.isRunning {
                        Text("You can continue while this downloads.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            BrainCard(title: "Not now", badge: nil,
                      detail: "Use the built-in commands only. You can add a model later from the NoHands menu.",
                      selected: model.brain == .skip, select: { model.brain = .skip }) { EmptyView() }
        }
    }

    private func isFailed(_ work: SetupModel.Work) -> Bool { if case .failed = work { true } else { false } }
}

private struct ReadyPage: View {
    @ObservedObject var model: SetupModel

    private let phrases: [(String, String)] = [
        ("“open Safari”", "opens an app"),
        ("“show numbers”, then “click 4”", "clicks anything on screen"),
        ("“start dictating” … “stop dictating”", "types what you say"),
        ("“scroll down”", "scrolls the page"),
        ("“go to sleep” / “wake up”", "stops and starts listening"),
        ("“stop”", "halts whatever NoHands is doing"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "You're all set",
                       subtitle: "NoHands lives in the menu bar at the top of your screen. Click its face icon for settings.")
            Text("Try it now").font(.headline)
            HStack(spacing: 20) {
                ForEach(SetupTryIt.allCases, id: \.self) { command in
                    Label("“\(command.rawValue)”", systemImage: model.tried.contains(command) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(model.tried.contains(command) ? brand : .primary)
                }
            }
            Text("More to say later").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(phrases, id: \.0) { phrase, meaning in
                    GridRow {
                        Text(phrase).fontWeight(.medium)
                        Text(meaning).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
            StatusLine(work: model.speech)
            if model.local.isRunning { StatusLine(work: model.local) }
            Toggle("Open NoHands when I log in", isOn: $model.startAtLogin).toggleStyle(.checkbox).padding(.top, 4)
        }
    }
}

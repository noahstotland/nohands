import AppKit
import Foundation
import NoHandsCore
import NoHandsMac

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let stateItem = NSMenuItem(title: MenuState.loading.text, action: nil, keyEquivalent: "")
    private let configItem = NSMenuItem(title: "config.json invalid: using defaults", action: nil, keyEquivalent: "")
    private let transcriptItem = NSMenuItem(title: "No speech yet", action: nil, keyEquivalent: "")
    private let recentItem = NSMenuItem(title: "Recent commands", action: nil, keyEquivalent: "")
    private let recentMenu = NSMenu(title: "Recent commands")
    private let viewLogsItem = NSMenuItem(title: "View Logs…", action: #selector(viewLogs), keyEquivalent: "")
    private let localModelItem = NSMenuItem(title: "", action: #selector(localModelClicked), keyEquivalent: "")
    private let localOfferItem = NSMenuItem(title: "", action: #selector(localOfferClicked), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "Pause Listening", action: #selector(togglePause), keyEquivalent: "")
    private let retryItem = NSMenuItem(title: "Retry", action: #selector(retry), keyEquivalent: "")
    private let accessibilityItem = NSMenuItem(title: "Grant Accessibility…", action: #selector(grantAccessibility), keyEquivalent: "")
    private let screenRecordingItem = NSMenuItem(title: "Grant Screen Recording…", action: #selector(grantScreenRecording), keyEquivalent: "")
    private let micItem = NSMenuItem(title: "Microphone denied — open Settings", action: #selector(openMicrophoneSettings), keyEquivalent: "")
    private let harnessItem = NSMenuItem(title: "Harness: checking…", action: nil, keyEquivalent: "")
    private let claudeItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let claudeUsageItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// What Claude cost: the last task and today (plan H2).
    private let claudeCostItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let taskScreenshotsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let checkClaudeItem = NSMenuItem(title: "Check Claude connection", action: #selector(checkClaude), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Start at Login", action: #selector(loginItemClicked), keyEquivalent: "")
    private let statusBarItem = NSMenuItem(title: "Status Bar", action: nil, keyEquivalent: "")
    private let statusBarMenu = NSMenu(title: "Status Bar")
    private static let statusBarDefaultsKey = "statusBarPosition"
    private let backendItem = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
    private let backendMenu = NSMenu(title: "Model")
    private let localModelsItem = NSMenuItem(title: "Local model", action: nil, keyEquivalent: "")
    private let localModelsMenu = NSMenu(title: "Local model")
    /// What the local server listed when the Local model submenu last opened: nil before the first read, `.some(nil)`
    /// when the server was not running (NH-405).
    private var localServerModels: Set<String>??
    private var localModelsReading = false
    private let speakItem = NSMenuItem(title: "Speak Feedback", action: nil, keyEquivalent: "")
    private let speakMenu = NSMenu(title: "Speak Feedback")
    private let packsItem = NSMenuItem(title: "Packs", action: nil, keyEquivalent: "")
    private let packsMenu = NSMenu(title: "Packs")
    private let packStore = PackStore()
    /// Created on first use, so nothing is built (or fetched) until the user opens Browse or checks for updates.
    private var packBrowser: PackBrowserController?
    private let claudeKeyItem = NSMenuItem(title: "Set Claude API key…", action: #selector(setClaudeKey), keyEquivalent: "")
    private let openConfigItem = NSMenuItem(title: "Open config.json…", action: #selector(openConfig), keyEquivalent: "")
    private let enrollItem = NSMenuItem(title: "Enroll My Voice…", action: #selector(enrollVoice), keyEquivalent: "")
    private let deleteVoiceItem = NSMenuItem(title: "Delete Voice Print", action: #selector(deleteVoicePrint), keyEquivalent: "")
    private let setupItem = NSMenuItem(title: "Setup Assistant…", action: #selector(openSetupAssistant), keyEquivalent: "")
    /// Opens the command bar (plan U1) and shows its shortcut; works whether or not the hotkey registered.
    private let commandBarItem = NSMenuItem(title: "Type a Request…", action: #selector(openCommandBar), keyEquivalent: "")
    private let commandBar = CommandBarController()
    private let commandBarHotkey = RegisteredHotkey()
    /// The first-run window (NH-237); listening waits while it is open.
    private var setupAssistant: SetupAssistantController?
    private var setupOpen = false
    private var pausedForSetup = false
    /// The assistant shows its Ready page (plan F5): listening runs, limited to the try-it commands (`tryItOnly`).
    private var setupTrying = false
    /// The speech model, started early while the assistant is open so it is downloaded by the time it closes.
    private var preparedTranscriber: Task<ParakeetTranscriber, any Error>?
    /// The enrolled voice (NH-220), read at launch; nil means every voice is heard, as before.
    private var voicePrint: VoicePrint?
    private var enrolling = false
    /// One speaker model for enrollment and the pipeline's check.
    private let speakerEmbedder = SpeakerEmbedder()
    /// agent-desktop, when found and permitted (see `HarnessStatus`); re-probed when the menu opens.
    private var harnessStatus: HarnessStatus?
    private var harnessProbeInFlight = false
    /// The harness the running pipeline was built with (built once at pipeline start); nil before it starts.
    private var pipelineHarnessKind: HarnessKind?
    /// What the running pipeline was built with, so a model switch can build a new observer and runner on the same AX query and harness.
    private var taskAX: AXQuery?
    private var pipelineHarness: (any DesktopHarness)?
    /// The last Claude check (kept in memory only) and whether one is running.
    private var lastClaudeCheck: (result: ClaudeCheckResult, time: String)?
    private var claudeChecking = false

    private let overlay = OverlayController()
    private let commandLog = CommandLogStore()
    /// The opt-in corrections log (NH-267); recording follows `correctionLog`.
    private let corrections = CorrectionLogStore()
    /// Saved routes (NH-46), read once at launch; matching and saving use the in-memory list.
    private let routeStore = RouteStore()
    /// Created on first show, so no command builds it unless the user opens the logs.
    private var logWindow: LogWindowController?
    private var config = AppConfig()
    private var configInvalid = false
    /// Whether config.json itself holds a key (the environment is ignored): as of launch, plus saves from the menu.
    private var fileHasKey = false
    /// A key was saved from the menu since launch. It applies after a restart, so the Claude row stays off and says so.
    private var keySavedThisSession = false
    private var pipeline: VoicePipeline?
    /// Keeps the screen watcher on the frontmost app while listening in command mode (NH-204).
    private let frontmostFollower = FrontmostFollower()
    private var pipelineStarting = false
    private var userPaused = false
    private var axPaused = false          // paused because Accessibility was revoked
    private var micGranted = false
    private var errorText: String?        // shown as "Error: …" with a Retry item
    private var mode: Mode = .command
    private var pollTimer: Timer?
    private var localStatus: LocalModelStatus = .notRunning
    private var pullTask: Task<Void, Never>?
    private var pullFailed = false
    /// `localModel` as config.json has it (nil when unset); `config.localModel` may hold an earlier default standing in.
    private var configuredLocalModel: String?
    /// The recommended model, offered while an earlier default stands in for it (`LocalModelChoice`).
    private var localOffer: String?
    private var statusInFlight = false
    private var launchedOllama = false
    private var lastWarm: ContinuousClock.Instant?
    private var warming = false
    private var packsObserver: (any NSObjectProtocol)?
    /// Installs a registry pack for an app with no pack when it comes to the front (NH-244); nil when `autoPacks` is off.
    private var autoPacks: AutoPackInstaller?
    private var activationObserver: (any NSObjectProtocol)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay.statusBarPosition = StatusBarPosition.stored(UserDefaults.standard.string(forKey: Self.statusBarDefaultsKey))
        commandLog.onChange = { [weak self] in self?.logWindow?.reload() }
        voicePrint = VoicePrintStore.load()
        buildMenu()
        // The CLI installs packs; it tells the app through this local notification (no payload), and the menu re-reads on open.
        packsObserver = DistributedNotificationCenter.default().addObserver(
            forName: PackStore.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.packsChanged() }
        }
        Task { await bootstrap() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pipeline?.stop()
    }

    // MARK: - menu

    /// The bundled no-hands bike rider glyph as a template image, or the `mic` symbol when the PNGs are missing (an unbundled `swift run`).
    private func menuBarImage() -> NSImage {
        guard let image = NSImage(named: "MenuBarIcon") else {
            return NSImage(systemSymbolName: "mic", accessibilityDescription: "NoHands") ?? NSImage()
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "NoHands"
        return image
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = menuBarImage()
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        menu.delegate = self
        stateItem.isEnabled = false
        configItem.isEnabled = false
        transcriptItem.isEnabled = false
        harnessItem.isEnabled = false
        claudeItem.isEnabled = false
        claudeUsageItem.isEnabled = false
        claudeUsageItem.isHidden = true
        claudeCostItem.isEnabled = false
        claudeCostItem.isHidden = true
        for item in [viewLogsItem, commandBarItem, checkClaudeItem, localModelItem, localOfferItem, pauseItem, retryItem, accessibilityItem, screenRecordingItem, micItem, loginItem, claudeKeyItem, openConfigItem, enrollItem, deleteVoiceItem, setupItem] { item.target = self }
        let title = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemRed])
        title.append(NSAttributedString(string: "Grant Accessibility…"))
        accessibilityItem.attributedTitle = title
        let recordingTitle = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemRed])
        recordingTitle.append(NSAttributedString(string: "Grant Screen Recording…"))
        screenRecordingItem.attributedTitle = recordingTitle
        for choice in BackendChoice.allCases {
            let item = NSMenuItem(title: choice.rawValue, action: #selector(backendChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            backendMenu.addItem(item)
        }
        backendMenu.addItem(.separator())
        localModelsMenu.delegate = self
        localModelsItem.submenu = localModelsMenu
        backendMenu.addItem(localModelsItem)
        backendItem.submenu = backendMenu
        for position in StatusBarPosition.allCases {
            let item = NSMenuItem(title: Self.statusBarTitle(position), action: #selector(statusBarChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = position.rawValue
            statusBarMenu.addItem(item)
        }
        statusBarItem.submenu = statusBarMenu
        for level in SpeakLevel.allCases {
            let item = NSMenuItem(title: level.rawValue.capitalized, action: #selector(speakChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level.rawValue
            speakMenu.addItem(item)
        }
        speakItem.submenu = speakMenu
        packsItem.submenu = packsMenu
        reloadPacks()
        refreshStatusBarMenu()
        let quit = NSMenuItem(title: "Quit NoHands", action: #selector(quit), keyEquivalent: "q")
        quit.target = self

        recentItem.submenu = recentMenu
        rebuildRecentMenu()
        for item in [stateItem, configItem, NSMenuItem.separator(), commandBarItem, transcriptItem, recentItem, viewLogsItem, localModelItem, localOfferItem, harnessItem, claudeItem, claudeUsageItem, claudeCostItem, taskScreenshotsItem, checkClaudeItem, NSMenuItem.separator(),
                     pauseItem, retryItem, accessibilityItem, screenRecordingItem, micItem, NSMenuItem.separator(), loginItem, statusBarItem, speakItem, enrollItem, deleteVoiceItem, packsItem, backendItem, claudeKeyItem, openConfigItem,
                     NSMenuItem.separator(), setupItem, quit] {
            menu.addItem(item)
        }
        statusItem.menu = menu
        installEditMenu()
        refresh()
    }

    /// An accessory app shows no main menu, but text fields get Cmd-V, Cmd-C, Cmd-X and Cmd-A only through one.
    /// This hidden Edit menu lets paste work in the API key field.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        for (title, selector, key) in [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                       ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
            edit.addItem(NSMenuItem(title: title, action: selector, keyEquivalent: key))
        }
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem(title: "NoHands", action: nil, keyEquivalent: ""))
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    /// Recomputes the status line, title and item visibility from current state.
    private func refresh() {
        let axGranted = Permissions.accessibilityGranted(prompt: false)
        let micDenied = Permissions.microphoneStatus() == .denied
        let state = MenuState.resolve(micDenied: micDenied, accessibilityGranted: axGranted, error: errorText,
                                      pipelineReady: pipeline != nil, paused: userPaused || axPaused)
        stateItem.title = state.text
        frontmostFollower.isEnabled = pipeline != nil && !userPaused && !axPaused && mode == .command
        retryItem.isHidden = !state.showsRetry
        configItem.isHidden = !configInvalid
        accessibilityItem.isHidden = axGranted
        let claudeTasks = ClaudeHandoff.taskConfig(config)
        screenRecordingItem.isHidden = !(claudeTasks.map { $0.visionEnabled || $0.conversationScreenshotsEnabled } ?? false)
            || Permissions.screenRecordingGranted()
        micItem.isHidden = !micDenied
        pauseItem.isHidden = pipeline == nil
        let isLocal = config.effectiveBackend == .local
        localModelItem.isHidden = !isLocal
        if isLocal {
            localModelItem.title = LocalModelMenu.text(localStatus, model: config.resolvedLocalModel,
                                                       ollamaInstalled: OllamaClient.installedAppURL() != nil)
            localModelItem.isEnabled = LocalModelMenu.actionable(localStatus)
            // An OpenAI-compatible server (NH-389): NoHands can't start it or download into it.
            if config.localAPI == .openai, localStatus != .ready {
                localModelItem.title = localStatus == .notRunning ? "Local server not running"
                    : "Load \(config.resolvedLocalModel) in your local server"
                localModelItem.isEnabled = false
            }
        }
        localOfferItem.isHidden = !isLocal || localOffer == nil || pullTask != nil
        if let localOffer { localOfferItem.title = LocalModelMenu.offerText(localOffer) }
        refreshClaudeItems()
        refreshBackendMenu()
        for item in speakMenu.items { item.state = item.representedObject as? String == config.speakFeedback.rawValue ? .on : .off }
        claudeKeyItem.title = fileHasKey ? "Change Claude API key…" : "Set Claude API key…"
        refreshLoginItem()
        pauseItem.title = userPaused ? "Resume Listening" : "Pause Listening"
        enrollItem.title = voicePrint == nil ? "Enroll My Voice…" : "Enroll My Voice Again…"
        // The menu enables items by their action, so an item is turned off by removing it.
        enrollItem.action = enrolling || micDenied ? nil : #selector(enrollVoice)
        deleteVoiceItem.isHidden = voicePrint == nil
        deleteVoiceItem.action = enrolling ? nil : #selector(deleteVoicePrint)
        if let harnessStatus { harnessItem.title = harnessStatus.menuText(inUse: pipelineHarnessKind) }
        statusItem.button?.title = " " + MenuState.title(mode: mode, paused: state == .paused)
        overlay.setAppState(state, mode: mode)
    }

    // MARK: - Claude status

    /// The Claude line (config and last check only, no network) and the check item. The menu autoenables items that
    /// have a target and action, so the item is disabled by removing its action, not by `isEnabled`.
    private func refreshClaudeItems() {
        let line = ClaudeStatus.menuLine(config: config, checking: claudeChecking, last: lastClaudeCheck)
        claudeItem.title = line
        if ClaudeStatus.showsCheckmark(checking: claudeChecking, last: lastClaudeCheck?.result) {
            let title = NSMutableAttributedString(string: "✓ ", attributes: [.foregroundColor: NSColor.systemGreen])
            title.append(NSAttributedString(string: line))
            claudeItem.attributedTitle = title
        } else {
            claudeItem.attributedTitle = nil
        }
        // The session's token total: counts only, no network. Hidden until the first call (and with no key or LLM off).
        let usageLine = ClaudeHandoff.taskConfig(config) != nil ? ClaudeUsageMeter.shared.total.menuLine : nil
        claudeUsageItem.title = usageLine ?? ""
        claudeUsageItem.isHidden = usageLine == nil
        // Cost by the last task and today (plan H2): estimates from the price table; only with a key (local costs nothing).
        applyDailyCap()
        let meter = ClaudeUsageMeter.shared
        let costLine = ClaudeStatus.hasKey(config) ? ClaudeCostText.menuLine(task: meter.task, today: meter.today) : nil
        claudeCostItem.title = costLine ?? ""
        claudeCostItem.isHidden = costLine == nil
        // Whether each conversation step sends a picture of the focused window (NH-206; `taskScreenshots`).
        taskScreenshotsItem.title = "Task screenshots: " + (ClaudeHandoff.taskConfig(config)?.conversationScreenshotsEnabled == true ? "on" : "off")
        taskScreenshotsItem.isHidden = ClaudeHandoff.taskConfig(config) == nil || config.taskLoop == .classic
        checkClaudeItem.action = claudeChecking || !ClaudeStatus.hasKey(config) ? nil : #selector(checkClaude)
    }

    /// Today's Claude cap (plan H2, `claudeDailyCapUSD`): with `auto` nothing is handed to Claude (`ClaudeHandoff.decide`)
    /// and with `claudeFirst` requests go to the local model while today is at the cap, back to Claude after midnight.
    /// With `claude` the task runner refuses each Claude task with the line.
    private func applyDailyCap() {
        let line = ClaudeUsageMeter.shared.dailyCapLine(capUSD: config.claudeDailyCapUSD)
        guard (line != nil) != config.claudeCapped else { return }
        config.claudeCapped = line != nil
        guard config.intentBackend == .auto || config.intentBackend == .claudeFirst, ClaudeStatus.hasKey(config) else { return }
        if let pipeline { switchPipelineBackend(pipeline) }
        PipelineLog.info("intent backend: \(Self.backendName(config.effectiveBackend)) (daily cap)")
        if line != nil { overlay.showHUD("today's Claude cap is spent: using the local model until midnight", duration: .seconds(4)) }
    }

    @objc private func checkClaude() {
        guard !claudeChecking, ClaudeStatus.hasKey(config) else { return }
        claudeChecking = true
        refresh()
        let check = ClaudeConnectionCheck(config: config)
        Task { @MainActor in
            let result = await check.run()
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            lastClaudeCheck = (result, formatter.string(from: Date()))
            claudeChecking = false
            refresh()
        }
    }

    // MARK: - model setting

    /// The title follows the backend in use; each row's checkmark and enabled state come from `BackendMenu`. A disabled
    /// row has its action removed, since the menu autoenables items that have one.
    private func refreshBackendMenu() {
        backendItem.title = BackendMenu.title(config: config)
        let rows = BackendMenu.rows(config: config, keySavedThisSession: keySavedThisSession)
        for item in backendMenu.items {
            guard let raw = item.representedObject as? String, let row = rows.first(where: { $0.choice.rawValue == raw }) else { continue }
            item.title = row.title
            item.state = row.checked ? .on : .off
            item.action = row.enabled ? #selector(backendChosen(_:)) : nil
        }
    }

    /// One pick, applied from the next command with no restart. The file is written first; if that fails the app stays
    /// on the old backend. Only `intentBackend` is applied live: other edits to config.json still wait for a restart.
    @objc private func backendChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = BackendChoice(rawValue: raw) else { return }
        // The checked row does nothing, so a file-only value (`claudeFirst`) stays until a real change.
        let rows = BackendMenu.rows(config: config, keySavedThisSession: keySavedThisSession)
        guard let row = rows.first(where: { $0.choice == choice }), !row.checked, row.enabled else { return }
        do {
            try ConfigFile.saveIntentBackend(choice, at: ConfigFile.defaultURL)
        } catch {
            modelSaveFailed(error)
            return
        }
        config.intentBackend = choice.intentBackend
        lastClaudeCheck = nil
        if config.effectiveBackend == .local { lastWarm = nil }
        if let pipeline { switchPipelineBackend(pipeline) }
        PipelineLog.info("intent backend: \(Self.backendName(config.effectiveBackend))")
        refresh()
        refreshLocalModel()
        let hud = switch choice {
        case .auto: "Using the local model first, then Claude, from the next command"
        case .claude: "Using Claude from the next command"
        case .local: "Using only the local model from the next command"
        }
        overlay.showHUD(hud, duration: .seconds(3))
    }

    /// Logs why a model pick could not be saved and says what to do in the HUD.
    private func modelSaveFailed(_ error: Error) {
        let hud: String
        switch error as? ConfigFile.SaveError {
        case .invalidJSON:
            PipelineLog.warning("couldn't switch model: config.json is not valid JSON")
            hud = "couldn't switch model: fix config.json, then try again"
        case .symlink:
            PipelineLog.warning("couldn't switch model: config.json or its folder is a symlink")
            hud = "couldn't switch model: replace the config.json link with a file"
        case .writeFailed(let code):
            PipelineLog.warning("couldn't switch model: write failed (\(code))")
            hud = "couldn't switch model: check ~/.config/nohands"
        case nil:
            PipelineLog.warning("couldn't switch model")
            hud = "couldn't switch model: check ~/.config/nohands"
        }
        overlay.showHUD(hud, duration: .seconds(4))
    }

    /// Shows the last list at once, then reads the server again (off the main thread, the client's 2 s timeout) and
    /// rebuilds the open submenu with what it lists.
    private func readLocalModels() {
        rebuildLocalModelsMenu()
        guard !localModelsReading else { return }
        localModelsReading = true
        let client = ollama
        Task {
            let names = await client.installedModels()
            localModelsReading = false
            localServerModels = .some(names)
            rebuildLocalModelsMenu()
        }
    }

    private func rebuildLocalModelsMenu() {
        localModelsMenu.removeAllItems()
        guard let names = localServerModels else {
            localModelsMenu.addItem(NSMenuItem(title: "Checking the local server…", action: nil, keyEquivalent: ""))
            return
        }
        for row in LocalModelPicker.rows(names: names, current: config.resolvedLocalModel, api: config.localAPI) {
            // No action leaves the row disabled: the menu autoenables items that have one.
            let item = NSMenuItem(title: row.title, action: row.model == nil ? nil : #selector(localModelChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.model
            item.state = row.checked ? .on : .off
            localModelsMenu.addItem(item)
        }
    }

    /// Writes `localModel` (nothing else) and applies it from the next command, the way a backend pick is applied.
    @objc private func localModelChosen(_ sender: NSMenuItem) {
        guard let model = sender.representedObject as? String, sender.state != .on else { return }
        do { try ConfigFile.saveLocalModel(model, at: ConfigFile.defaultURL) } catch {
            modelSaveFailed(error)
            return
        }
        config.localModel = model
        configuredLocalModel = model
        localOffer = nil
        lastWarm = nil
        if let pipeline { switchPipelineBackend(pipeline) }
        PipelineLog.info("local model: \(model)")
        refresh()
        refreshLocalModel()
        overlay.showHUD("Using \(model) from the next command", duration: .seconds(3))
    }

    // MARK: - spoken feedback

    @objc private func speakChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let level = SpeakLevel(rawValue: raw) else { return }
        applySpeakLevel(level)
        pipeline?.setSpeakLevel(level)
    }

    /// Saves `level` to config.json (the choice survives a restart) and checks its menu row. The pipeline applies it
    /// at once; it needs no restart. If the file cannot be written the level still applies for this session.
    /// Saves a look changed by voice (plan U3) to config.json, and keeps it for the next pipeline this session builds.
    /// If the file cannot be written the change still applies for this session.
    private func saveLook(_ look: Look, for change: LookChange) {
        config.moveStepPx = look.moveStepPx
        config.pointerGlideMs = look.pointerGlideMs
        config.labelSize = look.labelSize
        config.overlayOpacity = look.overlayOpacity
        do {
            try ConfigFile.saveLook(look, for: change, at: ConfigFile.defaultURL)
        } catch {
            PipelineLog.warning("couldn't save the pointer or overlay setting", detail: "\(error)")
            overlay.showHUD("changed, but not saved: check config.json", duration: .seconds(4))
        }
    }

    private func applySpeakLevel(_ level: SpeakLevel) {
        guard level != config.speakFeedback else { return }
        config.speakFeedback = level
        do {
            try ConfigFile.saveSpeakFeedback(level, at: ConfigFile.defaultURL)
        } catch {
            PipelineLog.warning("couldn't save spoken feedback setting", detail: "\(error)")
            overlay.showHUD("spoken feedback changed, but not saved: check config.json", duration: .seconds(4))
        }
        PipelineLog.info("speak feedback: \(level.rawValue)")
        refresh()
    }

    private static func backendName(_ backend: EffectiveBackend) -> String {
        switch backend {
        case .claude: "claude"
        case .local: "local"
        case .off: "off"
        }
    }

    /// The resolver for the backend in effect; nil when the model is off.
    private func makeResolver() -> (any IntentResolving)? {
        switch ModelRoute.host(for: .task, config: config) {
        case .claude?: ClaudeIntentResolver(config: config)
        case .loopback?: OllamaIntentResolver(config: config)
        case nil: nil
        }
    }

    /// Hands the pipeline a runner for the backend now in `config`: the resolver, the element cap and vision all follow it.
    private func switchPipelineBackend(_ pipeline: VoicePipeline) {
        guard let resolver = makeResolver(), let taskAX else { return }
        let observer = ScreenObserver(ax: taskAX, maxElements: config.observedElementCap, harness: pipelineHarness,
                                      snapshotTimeoutMs: config.agentDesktopSnapshotMs, watcher: ScreenWatcher.shared)
        pipeline.switchBackend(config: config, resolver: resolver, observer: observer)
        pipeline.resolverKind = Self.logResolver(config.effectiveBackend)
    }

    // MARK: - status bar setting

    private static func statusBarTitle(_ position: StatusBarPosition) -> String {
        switch position {
        case .off: "Off"
        case .corner: "Bottom Right"
        }
    }

    private func refreshStatusBarMenu() {
        for item in statusBarMenu.items {
            item.state = (item.representedObject as? String) == overlay.statusBarPosition.rawValue ? .on : .off
        }
    }

    @objc private func statusBarChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let position = StatusBarPosition(rawValue: raw) else { return }
        UserDefaults.standard.set(position.rawValue, forKey: Self.statusBarDefaultsKey)
        overlay.statusBarPosition = position
        refreshStatusBarMenu()
    }

    // MARK: - login item and config file

    /// Re-reads the system's registration state; it is never cached, so it is right after a relaunch and after
    /// the user removes the item in System Settings.
    private func refreshLoginItem() {
        let item = LoginItemMenu.item(for: LoginItem.state)
        loginItem.title = item.title
        loginItem.isEnabled = item.isEnabled
        switch item.checkmark {
        case .on: loginItem.state = .on
        case .off: loginItem.state = .off
        case .mixed: loginItem.state = .mixed
        }
    }

    @objc private func loginItemClicked() {
        do {
            switch LoginItemMenu.item(for: LoginItem.state).action {
            case .register: try LoginItem.register()
            case .unregister: try LoginItem.unregister()
            case .openSettings: LoginItem.openSettings()
            case .none: break
            }
        } catch {
            PipelineLog.warning("couldn't change Start at Login", detail: "\(error)")
            overlay.showHUD("couldn't change Start at Login: allow NoHands in Login Items", duration: .seconds(4))
        }
        refreshLoginItem()
    }

    @objc private func openConfig() {
        let url = ConfigFile.defaultURL
        do { _ = try ConfigFile.ensureExists(at: url) } catch {
            PipelineLog.warning("couldn't create config.json", detail: "\(url.path): \(error)")
            overlay.showHUD("couldn't create config.json: check ~/.config/nohands", duration: .seconds(4))
            return
        }
        let workspace = NSWorkspace.shared
        if workspace.urlForApplication(toOpen: url) == nil,
           let textEdit = workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            workspace.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            workspace.open(url)
        }
        overlay.showHUD("restart NoHands to apply config changes", duration: .seconds(4))
    }

    /// Asks for the key in a masked field and saves it to config.json. The key never reaches the menu, the HUD or the
    /// log: only fixed text (and the errno name of a failed write) is logged. It applies after a restart.
    @objc private func setClaudeKey() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = fileHasKey ? "Change Claude API key" : "Set Claude API key"
        alert.informativeText = "Applies after you restart NoHands. ANTHROPIC_API_KEY, if set, overrides this."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        // Listening stays off while the alert is open, so dictation can't type into the field and a spoken
        // "press return" can't press Save. If the user had already paused, it stays paused.
        let pausedForAlert = pipeline != nil && !userPaused && !axPaused
        if pausedForAlert { togglePause() }
        let response = alert.runModal()
        if pausedForAlert { togglePause() }
        defer { field.stringValue = "" }
        guard response == .alertFirstButtonReturn else { return }
        guard let key = ClaudeKeyEntry.normalized(field.stringValue) else { return }
        do {
            try ConfigFile.saveAnthropicKey(key, at: ConfigFile.defaultURL)
            fileHasKey = true
            keySavedThisSession = true
            PipelineLog.info("Claude key saved to config.json; restart to apply")
            overlay.showHUD("Claude key saved: restart NoHands to apply", duration: .seconds(4))
            refresh()
        } catch let error as ConfigFile.SaveError {
            let hud: String
            switch error {
            case .invalidJSON:
                PipelineLog.warning("couldn't save Claude key: config.json is not valid JSON")
                hud = "couldn't save key: fix config.json, then try again"
            case .symlink:
                PipelineLog.warning("couldn't save Claude key: config.json or its folder is a symlink")
                hud = "couldn't save key: replace the config.json link with a file"
            case .writeFailed(let code):
                PipelineLog.warning("couldn't save Claude key: write failed (\(code))")
                hud = "couldn't save key: check ~/.config/nohands"
            }
            overlay.showHUD(hud, duration: .seconds(4))
        } catch {
            PipelineLog.warning("couldn't save Claude key")
            overlay.showHUD("couldn't save key: check ~/.config/nohands", duration: .seconds(4))
        }
    }

    // MARK: - app packs

    /// Built-in packs plus the enabled installed ones, as of the last reload.
    private var packSet = PackSet.builtIns

    private var packsReloadPending = false

    /// The CLI's notification: one reload per 500 ms however many arrive, so a flood of them cannot keep the app reading disk.
    private func packsChanged() {
        guard !packsReloadPending else { return }
        packsReloadPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.packsReloadPending = false
            self?.reloadPacks()
        }
    }

    /// Re-reads the installed packs (on the CLI's notification, on menu open and after a toggle or remove), hands the
    /// pipeline the new set and rebuilds the Packs submenu. A pack that fails to load is shown as invalid and skipped.
    private func reloadPacks() {
        let entries: [PackStore.Entry]
        do { entries = try packStore.list() } catch {
            PipelineLog.warning("couldn't read installed packs", detail: "\(error)")
            entries = []
        }
        packSet = PackSet(installed: entries.compactMap { $0.enabled ? $0.pack : nil })
        pipeline?.setPacks(packSet)
        packsMenu.removeAllItems()
        addRegistryItems()
        guard !entries.isEmpty else {
            let none = NSMenuItem(title: "No packs installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            packsMenu.addItem(none)
            return
        }
        for entry in entries {
            let status = PackMenu.status(phrases: entry.pack?.phrases.count ?? 0,
                                         shadowed: packSet.shadowed.filter { $0.packID == entry.id }.count,
                                         invalidReason: entry.invalidReason)
            let line = NSMenuItem(title: status, action: nil, keyEquivalent: "")
            line.isEnabled = false
            let on = NSMenuItem(title: "On", action: #selector(packToggled(_:)), keyEquivalent: "")
            on.state = entry.enabled ? .on : .off
            let remove = NSMenuItem(title: "Remove…", action: #selector(packRemoveClicked(_:)), keyEquivalent: "")
            let submenu = NSMenu(title: entry.id)
            for item in [line, on, remove] {
                item.target = self
                item.representedObject = entry.id
                submenu.addItem(item)
            }
            let item = NSMenuItem(title: entry.pack.map { "\($0.name) \($0.version)" } ?? entry.id, action: nil, keyEquivalent: "")
            item.submenu = submenu
            packsMenu.addItem(item)
        }
    }

    /// Watches app activations and hands each to the auto pack installer, which looks the app up only when no pack
    /// covers it. Runs beside the voice pipeline: a slow or failed fetch never touches a command.
    private func startAutoPacks() {
        autoPacks = AutoPackInstaller.live(config: config, store: packStore)
        guard autoPacks != nil, activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier, name = app?.localizedName
            MainActor.assumeIsolated { self?.appActivated(bundleID: bundleID, name: name) }
        }
        let front = NSWorkspace.shared.frontmostApplication
        appActivated(bundleID: front?.bundleIdentifier, name: front?.localizedName)
    }

    private func appActivated(bundleID: String?, name: String?) {
        guard let installer = autoPacks else { return }
        Task { @MainActor [weak self] in
            let verb: String
            switch await installer.appCameToFront(bundleID) {
            case .installed: verb = "Added"
            case .made(let pack):
                verb = "Made"
                self?.submitMadePack(pack)
            case .skipped, .nothingFound, .failed: return
            }
            self?.reloadPacks()
            self?.overlay.showHUD("\(verb) \(PackSummary.printable(name ?? "app")) commands", duration: .seconds(3))
        }
    }

    /// Sends a model-made pack to the registry repo as a pull request when `submitPacks` is on (NH-246). Logged only.
    private func submitMadePack(_ pack: AppPack) {
        guard config.submitPacks else { return }
        guard let submitter = PackSubmitter.live() else {
            PipelineLog.info("pack submit: gh is not installed")
            return
        }
        Task.detached {
            switch await submitter.submit(pack, data: PackFile.encode(pack), enabled: true) {
            case .opened(let url): PipelineLog.info("pack submit: opened \(url)")
            case .skipped(let why): PipelineLog.info("pack submit: skipped, \(why)")
            case .failed(let why): PipelineLog.warning("pack submit failed", detail: why)
            }
        }
    }

    /// The registry line and the two items that reach it. Choosing one is the only way the app contacts the registry:
    /// it opens the Browse window, which fetches the list once.
    private func addRegistryItems() {
        let line = NSMenuItem(title: RegistryStatus(config: config).menuLine, action: nil, keyEquivalent: "")
        line.isEnabled = false
        packsMenu.addItem(line)
        for (title, action) in [("Browse…", #selector(packBrowseClicked)), ("Check for pack updates", #selector(packCheckUpdatesClicked))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            packsMenu.addItem(item)
        }
        let share = NSMenuItem(title: "Share Packs I Make", action: #selector(shareToggled), keyEquivalent: "")
        share.target = self
        share.state = config.submitPacks ? .on : .off
        packsMenu.addItem(share)
        packsMenu.addItem(.separator())
    }

    /// Flips `submitPacks` (NH-257): turning it on asks first, since the pull requests are public. Applies at once and
    /// is saved to config.json; if saving fails it still applies for this session.
    @objc private func shareToggled() {
        let on = !config.submitPacks
        if on {
            let alert = NSAlert()
            alert.messageText = "Share the packs NoHands makes?"
            alert.informativeText = "When NoHands makes a pack from an app's menus, it opens a pull request on the "
                + "NoHands pack registry (github.com/noahstotland/nohands-packs) so others can use it. Pull requests "
                + "are public and show your GitHub login and the app's name. Needs the GitHub CLI, logged in with gh auth login."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Share")
            guard runPausedAlert(alert) == .alertSecondButtonReturn else { return }
        }
        config.submitPacks = on
        do { try ConfigFile.saveSubmitPacks(on, at: ConfigFile.defaultURL) } catch {
            PipelineLog.warning("couldn't save the share setting", detail: "\(error)")
            overlay.showHUD("couldn't save the share setting: check config.json", duration: .seconds(4))
        }
        if on, PackSubmitter.findGH() == nil {
            overlay.showHUD("Sharing on: install the GitHub CLI and run gh auth login", duration: .seconds(5))
        }
        PipelineLog.info("share packs: \(on ? "on" : "off")")
        reloadPacks()
    }

    @objc private func packBrowseClicked() { showPackBrowser(.browse) }

    @objc private func packCheckUpdatesClicked() { showPackBrowser(.updates) }

    private func showPackBrowser(_ mode: PackBrowserController.Mode) {
        let browser = packBrowser ?? PackBrowserController(store: packStore) { [weak self] alert in
            self?.runPausedAlert(alert) ?? alert.runModal()
        }
        packBrowser = browser
        browser.show(mode, config: config)
    }

    /// Runs `alert` with listening off, so a spoken "press return" can't answer it. If the user had already paused, it stays paused.
    private func runPausedAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        let pausedForAlert = pipeline != nil && !userPaused && !axPaused
        if pausedForAlert { togglePause() }
        let response = alert.runModal()
        if pausedForAlert { togglePause() }
        return response
    }

    @objc private func packToggled(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        do { try packStore.setEnabled(id, sender.state != .on) } catch {
            PipelineLog.warning("couldn't change pack", detail: "\(error)")
            overlay.showHUD("couldn't change the pack: check ~/.config/nohands/packs", duration: .seconds(4))
        }
        reloadPacks()
    }

    @objc private func packRemoveClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove this pack?"
        alert.informativeText = "Its voice commands stop working. You can add the pack again with nohands-cli."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        // Listening stays off while the alert is open, so a spoken "press return" can't answer it.
        let pausedForAlert = pipeline != nil && !userPaused && !axPaused
        if pausedForAlert { togglePause() }
        let response = alert.runModal()
        if pausedForAlert { togglePause() }
        guard response == .alertSecondButtonReturn else { return }
        do { try packStore.remove(id) } catch {
            PipelineLog.warning("couldn't remove pack", detail: "\(error)")
            overlay.showHUD("couldn't remove the pack: check ~/.config/nohands/packs", duration: .seconds(4))
        }
        reloadPacks()
    }

    // MARK: - desktop harness

    /// The harness kind the pipeline runs with (native until it starts): what the local model is warmed for.
    private var harnessKind: HarnessKind { pipelineHarnessKind ?? .native }

    /// Re-reads the agent-desktop status (binary, version, Accessibility); the menu says when a restart is needed.
    private func probeHarness() async -> HarnessStatus {
        harnessProbeInFlight = true
        defer { harnessProbeInFlight = false }
        let status = await HarnessStatus.probe(config: config)
        harnessStatus = status
        refresh()
        return status
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === localModelsMenu { return readLocalModels() }
        refreshClaudeItems()
        refreshLoginItem()
        rebuildRecentMenu()
        reloadPacks()
        guard !harnessProbeInFlight else { return }
        Task { _ = await probeHarness() }
    }

    /// Newest first, one line per command; choosing one opens the View Logs window on it.
    private func rebuildRecentMenu() {
        recentMenu.removeAllItems()
        let entries = commandLog.log.entries
        if entries.isEmpty {
            let none = NSMenuItem(title: config.commandLog ? "No commands yet" : "Command log is off", action: nil, keyEquivalent: "")
            none.isEnabled = false
            recentMenu.addItem(none)
        }
        for entry in entries {
            let item = NSMenuItem(title: CommandLogText.menuLine(entry), action: #selector(recentCommandChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id.uuidString
            recentMenu.addItem(item)
        }
        recentMenu.addItem(.separator())
        let clear = NSMenuItem(title: "Clear Log", action: #selector(clearLog), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !entries.isEmpty
        recentMenu.addItem(clear)
        let keep = NSMenuItem(title: "Keep Command Log", action: #selector(toggleCommandLog), keyEquivalent: "")
        keep.target = self
        keep.state = config.commandLog ? .on : .off
        recentMenu.addItem(keep)
    }

    @objc private func clearLog() { commandLog.clear() }

    /// Flips `commandLog`, applies it at once and saves it to config.json. If the file cannot be written the change
    /// still applies for this session.
    @objc private func toggleCommandLog() {
        config.commandLog.toggle()
        commandLog.isRecording = config.commandLog
        do {
            try ConfigFile.saveCommandLog(config.commandLog, at: ConfigFile.defaultURL)
        } catch {
            PipelineLog.warning("couldn't save command log setting", detail: "\(error)")
            overlay.showHUD("couldn't save the log setting: check config.json", duration: .seconds(4))
        }
        PipelineLog.info("command log: \(config.commandLog ? "on" : "off")")
    }

    @objc private func recentCommandChosen(_ sender: NSMenuItem) {
        showLogs(selecting: (sender.representedObject as? String).flatMap(UUID.init(uuidString:)))
    }

    @objc private func viewLogs() { showLogs() }

    private func showLogs(selecting id: UUID? = nil) {
        let window = logWindow ?? LogWindowController(store: commandLog)
        logWindow = window
        window.show(selecting: id)
    }

    private static func logResolver(_ backend: EffectiveBackend) -> CommandLogEntry.Resolver {
        switch backend {
        case .claude: .claude
        case .local: .localModel
        case .off: .none
        }
    }

    private func apply(mode: Mode, transcript: String) {
        self.mode = mode
        if !transcript.isEmpty { transcriptItem.title = PipelineText.truncated(transcript) }
        refresh()
    }

    @objc private func togglePause() {
        guard let pipeline, !enrolling else { return }
        if userPaused {
            Task {
                do {
                    try await pipeline.resume()
                    userPaused = false
                } catch {
                    PipelineLog.error("resume failed", detail: "\(error)")
                    overlay.showHUD("microphone error")
                    errorText = "microphone failed"
                }
                refresh()
            }
        } else {
            pipeline.pause()
            userPaused = true
            refresh()
        }
    }

    // MARK: - voice enrollment (NH-220)

    /// Pauses listening, records each enrollment phrase for a few seconds with the phrase in the HUD, saves the print
    /// (numbers only) and hands it to the pipeline, then resumes. The recordings stay in memory.
    @objc private func enrollVoice() {
        guard !enrolling else { return }
        // A pipeline still starting would come up mid-enrollment and act on the phrases.
        guard !pipelineStarting else { overlay.showHUD("wait for the speech model, then enroll", duration: .seconds(3)); return }
        enrolling = true
        let resume = pipeline != nil && !userPaused
        if resume { pipeline?.pause(); userPaused = true }
        refresh()
        Task {
            defer { enrolling = false; refresh() }
            do {
                var clips: [[Float]] = []
                let count = VoiceEnrollment.phrases.count
                for (i, phrase) in VoiceEnrollment.phrases.enumerated() {
                    clips.append(try await VoiceEnrollment.record(seconds: VoiceEnrollment.clipSeconds) { [overlay] in
                        overlay.showHUD("say: \(phrase) (\(i + 1)/\(count))", duration: .seconds(VoiceEnrollment.clipSeconds))
                    })
                }
                overlay.showHUD("saving your voice print…")
                let print = try await VoiceEnrollment.voicePrint(from: clips, embedder: speakerEmbedder)
                try VoicePrintStore.save(print)
                voicePrint = print
                pipeline?.setVoicePrint(print)
                PipelineLog.info("voice enrolled from \(print.phrases) phrases")
                overlay.showHUD("voice enrolled: other voices are ignored", duration: .seconds(3))
            } catch let failure as VoiceEnrollment.Failure {
                PipelineLog.warning("enrollment failed", detail: "\(failure)")
                overlay.showHUD(failure == .embeddingFailed ? "enrollment failed: try again" : "not enough speech: enroll again",
                                duration: .seconds(4))
            } catch let failure as ConfigFile.SaveError {
                PipelineLog.warning("voice print not saved", detail: "\(failure)")
                overlay.showHUD("couldn't save the voice print: check ~/.config/nohands", duration: .seconds(4))
            } catch {
                PipelineLog.warning("enrollment failed", detail: "\(error)")
                overlay.showHUD("couldn't record: allow the microphone in Settings", duration: .seconds(4))
            }
            // Enrollment ending while the assistant is open hands the pause to it, so listening stays off.
            if resume, setupOpen {
                pausedForSetup = true
                return
            }
            guard resume, let pipeline else {
                if pipeline == nil { DispatchQueue.main.async { [weak self] in self?.startPipelineIfReady() } }   // after `enrolling` clears
                return
            }
            do {
                try await pipeline.resume()
                userPaused = false
            } catch {
                PipelineLog.error("resume after enrollment failed", detail: "\(error)")
                overlay.showHUD("microphone error")
                errorText = "microphone failed"
            }
        }
    }

    /// Deletes the voice print: every voice is acted on again, at once.
    @objc private func deleteVoicePrint() {
        do {
            try VoicePrintStore.delete()
        } catch {
            PipelineLog.warning("voice print not deleted", detail: "\(error)")
            overlay.showHUD("couldn't delete the voice print: check ~/.config/nohands", duration: .seconds(4))
            return
        }
        voicePrint = nil
        pipeline?.setVoicePrint(nil)
        overlay.showHUD("voice print deleted: every voice is heard", duration: .seconds(3))
        refresh()
    }

    @objc private func retry() {
        guard !enrolling else { return }
        errorText = nil
        if let pipeline {
            pipeline.stop()
            Task {
                do { try await pipeline.start(); userPaused = false } catch {
                    PipelineLog.error("retry failed", detail: "\(error)")
                    errorText = "microphone failed"
                }
                refresh()
            }
        } else {
            startPipelineIfReady()
        }
        refresh()
    }

    // MARK: - local model

    private var ollama: OllamaClient { OllamaClient(config: config) }

    /// Re-checks Ollama (never while a pull runs), launches it once if installed, and keeps the model warm.
    private func refreshLocalModel() {
        guard config.effectiveBackend == .local, pullTask == nil, !statusInFlight else { return }
        statusInFlight = true
        Task {
            let installed = await ollama.installedModels()
            statusInFlight = false
            guard pullTask == nil, config.effectiveBackend == .local else { return }
            let api = config.localAPI
            if let installed, api == .ollama { useLocalModel(installed: installed) }
            let model = config.resolvedLocalModel
            let status: LocalModelStatus = installed.map { api.lists(model, in: $0) ? .ready : .modelMissing } ?? .notRunning
            // A failed download stays visible until the user retries or the model turns up.
            localStatus = (pullFailed && status == .modelMissing) ? .downloadFailed : status
            if status == .ready { pullFailed = false }
            if status == .notRunning, api == .ollama, !launchedOllama, let app = OllamaClient.installedAppURL() {
                launchedOllama = true
                NSWorkspace.shared.open(app)
            }
            warmIfDue(model: model)
            refresh()
        }
    }

    /// Keeps a Mac that has an earlier default on it until the recommended model is downloaded, and offers that download.
    private func useLocalModel(installed: Set<String>) {
        let recommended = AppConfig.defaultLocalModel(physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory)
        let choice = LocalModelChoice.resolve(configured: configuredLocalModel, recommended: recommended, installed: installed)
        localOffer = choice.offer
        guard choice.model != config.resolvedLocalModel else { return }
        config.localModel = configuredLocalModel ?? (choice.model == recommended ? nil : choice.model)
        lastWarm = nil
        if let pipeline { switchPipelineBackend(pipeline) }
        PipelineLog.info("local model: \(config.resolvedLocalModel)")
    }

    @objc private func localOfferClicked() {
        guard let localOffer else { return }
        startPull(model: localOffer)
    }

    private func warmIfDue(model: String) {
        // A status check that lands after a switch away from the local model must not warm it.
        guard config.effectiveBackend == .local else { return }
        let listening = pipeline != nil && !userPaused && !axPaused
        let now = ContinuousClock.now
        guard !warming, WarmPolicy.shouldWarm(now: now, last: lastWarm, listening: listening, status: localStatus) else { return }
        warming = true
        lastWarm = now
        Task {
            defer { warming = false }
            let router = LoopChooser.useRouter(config.localTasks, backend: config.effectiveBackend)
            do { try await ollama.warm(model: model, harness: harnessKind, router: router) } catch {
                PipelineLog.warning("local model warm-up failed")
            }
        }
    }

    @objc private func localModelClicked() {
        guard config.localAPI == .ollama else { return }
        switch localStatus {
        case .notRunning:
            if let app = OllamaClient.installedAppURL() {
                NSWorkspace.shared.open(app)
            } else if let url = URL(string: "https://ollama.com/download") {
                NSWorkspace.shared.open(url)
            }
        case .modelMissing, .downloadFailed:
            startPull(model: config.resolvedLocalModel)
        case .downloading, .ready:
            break
        }
    }

    private func startPull(model: String) {
        guard pullTask == nil else { return }
        pullFailed = false
        localStatus = .downloading(nil)
        refresh()
        pullTask = Task {
            let client = ollama
            let last = PercentThrottle()
            do {
                try await client.pull(model: model) { [weak self] p in
                    guard last.shouldReport(p) else { return }
                    Task { @MainActor in
                        guard let self, self.pullTask != nil else { return }
                        self.localStatus = .downloading(p)
                        self.refresh()
                    }
                }
                pullTask = nil
                localStatus = await client.status(model: model)
            } catch {
                pullTask = nil
                pullFailed = true
                localStatus = .downloadFailed
                PipelineLog.warning("local model download failed")
            }
            refresh()
        }
    }

    @objc private func grantAccessibility() { Permissions.openAccessibilitySettings() }

    @objc private func grantScreenRecording() {
        Permissions.requestScreenRecording()
        Permissions.openScreenRecordingSettings()
    }

    @objc private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        pipeline?.stop()
        NSApp.terminate(nil)
    }

    // MARK: - setup assistant (NH-237)

    @objc private func openSetupAssistant() { showSetupAssistant() }

    /// Opens the assistant (or brings it forward). Listening pauses while it is open, so dictation can't type into the
    /// key field and a spoken "press return" can't press its buttons; a pipeline not yet started waits for it to close.
    /// The Ready page is the exception: there, only the try-it commands and a stop act (`setupTryIt`).
    private func showSetupAssistant(at start: SetupStep? = nil) {
        setupOpen = true
        pipeline?.tryItOnly = true
        holdListeningForSetup()
        if pipeline == nil { _ = speechModel() }
        let controller = setupAssistant ?? SetupAssistantController()
        setupAssistant = controller
        controller.onClose = { [weak self] in self?.setupClosed() }
        controller.show(start: start, hooks: setupHooks())
    }

    /// While the assistant is open, listening stays off as a user pause that is handed back when it closes. Runs when it
    /// opens and when a pipeline finishes starting meanwhile; enrollment hands over its own pause, and the Accessibility
    /// resume already waits while `userPaused` is set.
    private func holdListeningForSetup() {
        guard setupOpen, !setupTrying, let pipeline, !userPaused, !enrolling else { return }
        pipeline.pause()
        userPaused = true
        pausedForSetup = true
        refresh()
    }

    /// The Ready page came up (true) or was left with Go Back (false). On it, listening resumes (or starts, once the
    /// speech model is ready) limited to the try-it commands; the pipeline keeps that limit until the window closes.
    private func setupTryIt(_ on: Bool) {
        guard setupOpen, on != setupTrying else { return }
        setupTrying = on
        guard on else { holdListeningForSetup(); return }
        if pausedForSetup {
            pausedForSetup = false
            if userPaused { togglePause() }
        }
        startPipelineIfReady()
    }

    private func setupClosed() {
        setupOpen = false
        setupTrying = false
        pipeline?.tryItOnly = false
        if pausedForSetup {
            pausedForSetup = false
            if userPaused { togglePause() }
        }
        // A start that failed before (offline at launch, say) gets another go: the assistant may have fetched the model.
        if pipeline == nil, !pipelineStarting { errorText = nil }
        refresh()
        startPipelineIfReady()
    }

    private func setupHooks() -> SetupHooks {
        SetupHooks(
            config: { [unowned self] in config },
            saveClaudeKey: { [unowned self] key in
                try ConfigFile.saveAnthropicKey(key, at: ConfigFile.defaultURL)
                // Applied at once: the pipeline is built (or switched, below) from this config.
                config.anthropicAPIKey = key
                fileHasKey = true
                keySavedThisSession = false
                lastClaudeCheck = nil
                PipelineLog.info("Claude key saved to config.json from setup")
            },
            chooseBackend: { [unowned self] choice in
                do { try ConfigFile.saveIntentBackend(choice, at: ConfigFile.defaultURL) } catch {
                    PipelineLog.warning("couldn't save the model choice from setup", detail: "\(error)")
                }
                config.intentBackend = choice.intentBackend
                if let pipeline { switchPipelineBackend(pipeline) }
                PipelineLog.info("intent backend: \(Self.backendName(config.effectiveBackend))")
                refresh()
                refreshLocalModel()
            },
            tryCommands: { [unowned self] on in setupTryIt(on) },
            speechReady: { [unowned self] in
                if pipeline != nil { return true }
                do {
                    _ = try await speechModel().value
                    return true
                } catch {
                    preparedTranscriber = nil
                    PipelineLog.warning("speech model download failed during setup", detail: "\(error)")
                    return false
                }
            },
            finish: { [unowned self] startAtLogin in
                UserDefaults.standard.set(true, forKey: SetupDefaults.completed)
                if startAtLogin, LoginItem.state == .notRegistered {
                    do { try LoginItem.register() } catch {
                        PipelineLog.warning("couldn't turn on Start at Login from setup", detail: "\(error)")
                    }
                }
                setupAssistant?.close()
            })
    }

    /// The speech model load, shared by the assistant (which starts it early) and the pipeline start.
    private func speechModel() -> Task<ParakeetTranscriber, any Error> {
        if let preparedTranscriber { return preparedTranscriber }
        let version = config.asrModelVersion
        let task = Task { try await ParakeetTranscriber(version: version) }
        preparedTranscriber = task
        return task
    }

    /// After a move from the disk image, the new copy ejects it once the old instance (which ran from it) has quit.
    private func ejectMovedDiskImage() {
        let defaults = UserDefaults.standard
        guard let volume = defaults.string(forKey: SetupDefaults.ejectVolume) else { return }
        defaults.removeObject(forKey: SetupDefaults.ejectVolume)
        guard volume.hasPrefix("/Volumes/"), !volume.dropFirst(9).contains("/") else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: volume)) } catch {
                PipelineLog.info("left the NoHands disk image mounted", detail: "\(error)")
            }
        }
    }

    // MARK: - startup

    private func loadConfig() {
        let url = ConfigFile.defaultURL
        let env = ProcessInfo.processInfo.environment
        let data = try? Data(contentsOf: url)   // missing file -> defaults
        do {
            config = try AppConfig.load(from: data, environment: env)
            fileHasKey = (try? AppConfig.load(from: data, environment: [:]))?.anthropicAPIKey?.isEmpty == false
            // A count only: the words are never logged.
            if config.vocabulary.skipped > 0 {
                PipelineLog.warning("vocabulary: skipped \(config.vocabulary.skipped) entries (see docs/configuration.md)")
            }
            if config.macros.skipped > 0 {
                PipelineLog.warning("macros: skipped \(config.macros.skipped) (see docs/configuration.md)")
            }
            // An agent key that fell back (plan A3): one line each.
            for note in config.agentNotes { PipelineLog.warning(note) }
            if fileHasKey,
               let perms = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int,
               ConfigFileSecurity.isTooOpen(posixPermissions: perms) {
                PipelineLog.warning("config.json contains an API key but is readable by other users; run: chmod 600 \(url.path)")
            }
        } catch {
            // Never log file contents (they may hold the API key).
            PipelineLog.error("config.json is not valid JSON (\(url.path)); using defaults")
            config = (try? AppConfig.load(from: nil, environment: env)) ?? AppConfig()
            configInvalid = true
        }
        configuredLocalModel = config.localModel
    }

    private func bootstrap() async {
        loadConfig()
        commandLog.isRecording = config.commandLog
        corrections.isRecording = config.correctionLog
        startAutoPacks()
        let defaults = UserDefaults.standard
        // A copy that the assistant just moved into Applications carries on from the page it stopped at.
        let resume = defaults.string(forKey: SetupDefaults.resumeStep).flatMap(SetupStep.init(rawValue:))
        defaults.removeObject(forKey: SetupDefaults.resumeStep)
        ejectMovedDiskImage()
        micGranted = Permissions.microphoneStatus() == .granted
        if resume != nil || SetupFlow.showOnLaunch(completed: defaults.bool(forKey: SetupDefaults.completed), micGranted: micGranted,
                                                   accessibilityGranted: Permissions.accessibilityGranted(prompt: false)) {
            // The assistant asks for each permission with an explanation, instead of the bare prompts at launch.
            showSetupAssistant(at: resume)
        } else {
            micGranted = await Permissions.requestMicrophone()
            _ = Permissions.accessibilityGranted(prompt: true)
        }
        // Shown after the permission prompts so it is not buried; it also stays in the menu.
        if configInvalid { overlay.showHUD("config.json invalid: using defaults", duration: .seconds(4)) }
        setUpCommandBar()
        refresh()
        refreshLocalModel()
        startPipelineIfReady()
        schedulePoll(every: 2)
    }

    /// The command bar (plan U1): its hotkey (one HUD line when the value falls back or another app holds it) and the
    /// pipeline it hands typed requests to. The menu item opens the bar either way.
    private func setUpCommandBar() {
        commandBar.onSubmit = { [weak self] text in
            guard let self else { return }
            guard let pipeline = self.pipeline, await pipeline.handleTyped(text) else {
                if self.pipeline == nil || self.userPaused || self.axPaused {
                    self.overlay.showHUD("NoHands is paused: resume listening to run typed requests", duration: .seconds(3))
                }
                return
            }
        }
        commandBar.isRunning = { [weak self] in self?.pipeline?.hasRunningRequest ?? false }
        commandBar.onStop = { [weak self] in
            guard let pipeline = self?.pipeline else { return }
            Task { await pipeline.handleTyped("stop") }   // Escape is a typed "stop": the same path, the same stop
        }
        let setting = config.commandBarShortcut
        var line: String?
        if case .fallback(_, let why) = setting { line = why }
        if let hotkey = setting.hotkey {
            switch commandBarHotkey.register(hotkey, action: { [weak self] in self?.commandBar.toggle() }) {
            case .registered:
                commandBar.shortcut = hotkey.display
                commandBarItem.title = "Type a Request…  \(hotkey.display)"
            case .taken:
                line = "\(hotkey.display) is used by another app: type requests from the menu, or set commandBarHotkey"
            case .failed:
                line = "couldn't register \(hotkey.display): type requests from the menu, or set commandBarHotkey"
            }
        }
        if let line { overlay.showHUD(line, duration: .seconds(5)) }
    }

    @objc private func openCommandBar() { commandBar.toggle() }

    private func schedulePoll(every seconds: TimeInterval) {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPermissions() }
        }
    }

    /// Runs every 2 s until the pipeline is up, then every 5 s for the app's lifetime.
    private func pollPermissions() {
        if !micGranted { micGranted = Permissions.microphoneStatus() == .granted }
        let axGranted = Permissions.accessibilityGranted(prompt: false)
        if let pipeline {
            if !axGranted, !axPaused {
                pipeline.pause()
                axPaused = true
            } else if axGranted, axPaused {
                axPaused = false
                if !userPaused {
                    Task {
                        do { try await pipeline.resume() } catch {
                            PipelineLog.error("resume after Accessibility grant failed", detail: "\(error)")
                            errorText = "microphone failed"
                        }
                        refresh()
                    }
                }
            }
        } else {
            startPipelineIfReady()
        }
        refreshLocalModel()
        refresh()
    }

    private func startPipelineIfReady() {
        guard pipeline == nil, !pipelineStarting, !enrolling, !setupOpen || setupTrying, errorText == nil, micGranted,
              Permissions.accessibilityGranted(prompt: false) else { return }
        pipelineStarting = true
        overlay.showHUD("loading speech model…", duration: .seconds(3))
        Task {
            defer { pipelineStarting = false; refresh() }
            do {
                let transcriber = try await speechModel().value
                preparedTranscriber = nil
                // The menu can switch backend while the speech model loads; remember which one the pipeline starts on.
                let builtBackend = config.effectiveBackend
                let resolver = makeResolver()
                let ax = AXQuery()
                // agent-desktop, when installed and permitted: the task loop observes and acts through it.
                let status = await probeHarness()
                let harness = status.makeHarness(config: config)
                pipelineHarnessKind = harness == nil ? .native : .agentDesktop
                PipelineLog.info("harness: \(status.text)")
                // Tasks observe, and the executor looks for a media player, with their own, larger AX budget:
                // Chrome's toolbar alone exhausts the default one.
                let taskAX = AXQuery(budget: .milliseconds(1000), maxNodes: 6000)
                self.taskAX = taskAX
                pipelineHarness = harness
                let executor = ActionExecutor(input: CGEventInputSynthesizer(), ax: ax, overlay: overlay, config: config,
                                              harness: harness, mediaAX: taskAX, hardware: HIDInputReader(),
                                              labelWalker: taskAX, watcher: ScreenWatcher.shared)
                let observer = ScreenObserver(ax: taskAX,
                                              maxElements: config.observedElementCap, harness: harness,
                                              snapshotTimeoutMs: config.agentDesktopSnapshotMs, watcher: ScreenWatcher.shared)
                let p = VoicePipeline(config: config, transcriber: transcriber, resolver: resolver,
                                      executor: executor, overlay: overlay, ax: ax, observer: observer, harness: harness,
                                      commandLog: commandLog, routes: routeStore, corrections: corrections,
                                      memory: MemoryStore())
                p.resolverKind = Self.logResolver(builtBackend)
                p.setPacks(packSet)
                p.speakerEmbedder = speakerEmbedder
                p.setVoicePrint(voicePrint)
                p.onStatus = { [weak self] mode, transcript in self?.apply(mode: mode, transcript: transcript) }
                p.onSpeakLevelChange = { [weak self] level in self?.applySpeakLevel(level) }
                p.onLookChange = { [weak self] look, change in self?.saveLook(look, for: change) }
                p.onNotice = { PipelineLog.info("notice: \($0)") }
                p.onError = { [weak self] message in self?.errorText = message; self?.refresh() }
                p.onCommandRun = { [weak self] actions in self?.setupAssistant?.commandRan(actions) }
                p.tryItOnly = setupOpen
                try await p.start()
                pipeline = p
                p.tryItOnly = setupOpen   // the assistant may have opened or closed while it started
                holdListeningForSetup()
                PipelineLog.info("intent backend: \(Self.backendName(builtBackend))")
                if config.effectiveBackend != builtBackend { switchPipelineBackend(p) }
                schedulePoll(every: 5)
                overlay.showHUD("NoHands is listening", duration: .seconds(2))
            } catch {
                preparedTranscriber = nil
                PipelineLog.error("failed to start pipeline", detail: "\(error)")
                errorText = "start failed"
                overlay.showHUD("failed to start: \(error.localizedDescription)", duration: .seconds(5))
            }
        }
    }
}

/// Reports a pull progress value only when the whole percent changes.
private final class PercentThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent = -1
    func shouldReport(_ p: Double?) -> Bool {
        let pct = p.map { Int(($0 * 100).rounded()) } ?? -1
        lock.lock(); defer { lock.unlock() }
        guard pct != lastPercent else { return false }
        lastPercent = pct
        return true
    }
}

import Foundation
import CoreGraphics
import NoHandsCore

/// What the executor needs from the accessibility layer (AXQuery conforms).
public protocol ElementProviding: Sendable {
    func actionableElements() -> [UIElementInfo]
    /// The same walk with screen rects read by the caller (on the main actor), for walks run off it.
    func actionableElements(screens: [CGRect]) -> [UIElementInfo]
    func screenRectsCG() -> [CGRect]
    func activate(appNamed: String) -> Bool
    /// Opens `url` in the named app, or in the default handler when nil. Returns the handling app's name
    /// ("" if unknown) so the caller can wait for it; nil when the named app does not exist.
    func open(url: URL, appNamed: String?) -> String?
    func frontmostAppName() -> String?
    /// Whether the frontmost app has a focused window (a cold-launched browser is frontmost before it has one).
    func frontmostHasWindow() -> Bool
    func focusedWindowTitle() -> String?
    func webURL() -> String?
    /// True once right after a walk first exposed the frontmost Chromium app's page tree (which appears a moment
    /// later): the caller should re-observe before trusting the element list. Reading it clears it.
    func didJustExpose() -> Bool
    /// The frontmost app's focused window frame in CG (top-left origin) coordinates; nil when it has none.
    func focusedWindowFrame() -> CGRect?
    /// Moves and resizes the focused window to `frame` (CG coordinates). False when there is no window or the
    /// app refused.
    func setFocusedWindowFrame(_ frame: CGRect) -> Bool
    /// Screen areas a window may occupy (minus menu bar and Dock), CG coordinates, same order as `screenRectsCG()`.
    func visibleScreenRectsCG() -> [CGRect]
    /// The frame (CG coordinates) of the search box in the frontmost window, when it shows one: a page's own
    /// search field first, else the app's. Never a browser's address bar.
    func searchFieldFrame() -> CGRect?
    /// Walks the focused window, offscreen parts included, for an element or text matching `words` (see
    /// `PageFind.Matcher`); the match is remembered for `scrollIntoView`. Honors the calling task's cancellation.
    func findOnPage(words: String) -> UIElementInfo?
    /// The visible text of the focused window's page in reading order (see `AXQuery.pageText`); empty when there is
    /// none. Honors the calling task's cancellation.
    func pageText() -> [String]
    /// Scrolls the element `findOnPage` just returned into view and returns its frame (CG coordinates) once it is on
    /// a screen; nil when it cannot be scrolled or never arrives.
    func scrollIntoView(_ element: UIElementInfo) async -> CGRect?
    /// Whether the frontmost app is a web browser (its address bar searches the web).
    func frontmostIsBrowser() -> Bool
    /// The frontmost browser's name and its windows and tabs, with opaque ids that stay the same for the same window
    /// or tab, across commands and tasks (NH-235); nil when the frontmost app is not a browser. The name is of the app
    /// the windows were read from.
    func browserWindows() -> (app: String, windows: [BrowserWindow])?
    /// Closes the tab or window `id` names with its own close button. `.noControl` when it has none.
    func closeBrowserTab(id: String) -> BrowserActionResult
    func closeBrowserWindow(id: String) -> BrowserActionResult
    /// Makes the tab `id` the selected one.
    func selectBrowserTab(id: String) -> BrowserActionResult
    func browserTabIsSelected(id: String) -> Bool
    /// Whether the tab `id` belongs to the frontmost app and to that app's focused window: the only place a
    /// keyboard shortcut reaches it.
    func browserTabIsInFrontWindow(id: String) -> Bool
    /// The start or end of a task: ids not used for longest may be forgotten. An id is never reused for another element.
    func resetBrowserTokens()
    /// Whether the frontmost app's focused element takes typed text (never a password field).
    func isTextFocused() -> Bool
    /// The focused text field's value, selection and caret line (UTF-16); nil when there is none or it cannot be read
    /// in time (over 200,000 units, a slow app, a password field). Blocks up to its budget: call it off the main actor.
    func focusedText() -> FocusedText?
    /// Selects `span` in the focused field and reads it back: true only when the field took it.
    func setSelection(_ span: TextSpan) -> Bool
    /// The front app's selected text (NH-399); `.secure` in a password field. Blocks briefly: call it off the main actor.
    func selectedText() -> SelectionRead
    /// Whether the focused window is in full screen; nil when unknown.
    func focusedWindowIsFullScreen() -> Bool?
    /// Whether the focused element takes typed text.
    func focusedElementIsTextInput() -> Bool
    /// The title of the control under `point` (CG coordinates), read live: the element there, else its nearest titled
    /// ancestor within a few levels. nil when nothing titled is there or the app does not answer in time.
    func elementTitle(at point: CGPoint) -> String?
    /// What a press at `point` (CG coordinates) lands on, read live: one hit per app read there (the window's owner,
    /// and the frontmost app when it differs), `.unreadable` where the hit test failed (NH-217).
    func hitTest(at point: CGPoint) -> [PointHit]
    /// The title of the frontmost app's focused control when Return or Space would press it (a button, link or menu
    /// button); nil for anything else or when it cannot be read.
    func focusedElementTitle() -> String?
    /// The app in front and its focused element, read just before typing (see `FocusCheck`).
    func focusSnapshot() -> FocusSnapshot
    /// An element the last walk of this provider returned, re-read at the moment of a click (see `ClickCheck`); nil when
    /// this provider cannot tell it apart from another element. Its frame must be unchanged unless `allowMoved`
    /// (`ClickCheck.mayFollowMove`), when a matching role and title do.
    func recheck(_ element: UIElementInfo, screens: [CGRect], allowMoved: Bool) -> ElementRecheck?
    /// Presses the element with its own action (same match as `recheck`); false when it has none or it is gone.
    func pressElement(_ element: UIElementInfo, allowMoved: Bool) -> Bool
}

/// How a request to act on a browser tab or window went.
public enum BrowserActionResult: Equatable, Sendable {
    case done
    /// The tab or window no longer exists.
    case gone
    /// It has no control for that (a tab with no close button): the caller falls back to a shortcut.
    case noControl
    case failed(String)
}

extension ElementProviding {
    public func searchFieldFrame() -> CGRect? { nil }
    public func findOnPage(words: String) -> UIElementInfo? { nil }
    public func pageText() -> [String] { [] }
    public func scrollIntoView(_ element: UIElementInfo) async -> CGRect? { nil }
    public func frontmostIsBrowser() -> Bool { false }
    public func browserWindows() -> (app: String, windows: [BrowserWindow])? { nil }
    public func closeBrowserTab(id: String) -> BrowserActionResult { .failed("no browser tabs") }
    public func closeBrowserWindow(id: String) -> BrowserActionResult { .failed("no browser windows") }
    public func selectBrowserTab(id: String) -> BrowserActionResult { .failed("no browser tabs") }
    public func browserTabIsSelected(id: String) -> Bool { false }
    public func browserTabIsInFrontWindow(id: String) -> Bool { false }
    public func resetBrowserTokens() {}
    public func isTextFocused() -> Bool { false }
    public func focusedText() -> FocusedText? { nil }
    public func setSelection(_ span: TextSpan) -> Bool { false }
    public func selectedText() -> SelectionRead { .none }
    public func focusedWindowIsFullScreen() -> Bool? { nil }
    public func focusedElementIsTextInput() -> Bool { false }
    public func elementTitle(at point: CGPoint) -> String? { nil }
    /// Unreadable: a provider that cannot hit-test fails closed (NH-217).
    public func hitTest(at point: CGPoint) -> [PointHit] { [.unreadable] }
    public func focusedElementTitle() -> String? { nil }
    public func focusSnapshot() -> FocusSnapshot { FocusSnapshot() }
    public func recheck(_ element: UIElementInfo, screens: [CGRect], allowMoved: Bool) -> ElementRecheck? { nil }
    public func pressElement(_ element: UIElementInfo, allowMoved: Bool) -> Bool { false }
    public func focusedWindowTitle() -> String? { nil }
    public func webURL() -> String? { nil }
    public func didJustExpose() -> Bool { false }
    public func open(url: URL, appNamed: String?) -> String? { nil }
    public func frontmostHasWindow() -> Bool { true }
    public func actionableElements(screens: [CGRect]) -> [UIElementInfo] { actionableElements() }
    public func focusedWindowFrame() -> CGRect? { nil }
    public func setFocusedWindowFrame(_ frame: CGRect) -> Bool { false }
    public func visibleScreenRectsCG() -> [CGRect] { screenRectsCG() }
}

extension AXQuery: ElementProviding {
    public func screenRectsCG() -> [CGRect] { AXQuery.screenRectsCG() }
    public func visibleScreenRectsCG() -> [CGRect] { AXQuery.visibleScreenRectsCG() }
}

/// What the executor needs from the overlay (OverlayController conforms).
@MainActor public protocol OverlayPresenting: AnyObject {
    var state: OverlayState { get }
    func showGrid(_ grid: GridModel)
    func showLabels(_ labels: [Int: UIElementInfo])
    func hide()
    /// A transient notice that is not about a prompt (loading, listening, an error).
    func showHUD(_ text: String, duration: Duration)
    /// The badges' number size in points and the badges' and grid's opacity in percent (plan U3); redraws what shows.
    func setLook(labelSize: Int, overlayOpacity: Int)
    /// The prompt's row on the board at the top of the screen: its words and how far it has got. Reporting an
    /// unknown id adds the row; reporting a known one updates it.
    func report(_ id: Int, text: String, status: PromptStatus)
    /// A running task's step trail, for the prompt's row. Ignored for an unknown id or a finished row.
    func report(_ id: Int, trail: TaskTrail)
    func screenBoundsCG(containing point: CGPoint) -> CGRect
    /// A ring at a click point (CG coordinates) that fades out by itself.
    func markClick(at point: CGPoint)
    /// Shows or updates the draft card (plan C4), multi-line and without taking keyboard focus. False when this
    /// overlay cannot show one: the card then sends nothing.
    func showDraftCard(_ content: DraftCardContent) -> Bool
    func hideDraftCard()
    /// Shows or replaces the answer panel (plan C6), multi-line and never key. False when this overlay cannot show one.
    func showAnswerPanel(_ content: AnswerPanelContent) -> Bool
    func hideAnswerPanel()
}

extension OverlayPresenting {
    public func showHUD(_ text: String) { showHUD(text, duration: .seconds(1.5)) }
    public func markClick(at point: CGPoint) {}
    public func setLook(labelSize: Int, overlayOpacity: Int) {}
    public func showDraftCard(_ content: DraftCardContent) -> Bool { false }
    public func hideDraftCard() {}
    public func showAnswerPanel(_ content: AnswerPanelContent) -> Bool { false }
    public func hideAnswerPanel() {}
}

extension OverlayController: OverlayPresenting {
    public func screenBoundsCG(containing point: CGPoint) -> CGRect { OverlayController.screenBoundsCG(containing: point) }
}

@MainActor public final class ActionExecutor {
    /// Guards against runaway LLM output being typed into the focused app.
    public static let maxTypedCharacters = 2000
    static let pointerUnknown = "pointer position unknown"
    public static let cancelled = "cancelled"

    static let needsHarness = "needs agent-desktop"
    public static let elementChanged = "element changed, look again"
    static let readingLimit = 300
    static let noPageText = "no text on this page"
    /// How long each synthesized click holds the button between down and up, so apps register it.
    static let clickHoldMs = 30
    /// Typed text goes out in pieces of this many UTF-16 units, with a focus check between them.
    static let typingPiece = 60

    let input: any InputSynthesizing
    let ax: any ElementProviding
    private let overlay: any OverlayPresenting
    private let config: AppConfig
    /// agent-desktop, when installed and chosen; nil runs every action natively.
    let harness: (any DesktopHarness)?
    /// Where "menu <words>" looks for the item to press, before agent-desktop.
    let menus: any MenuReading
    let clipboard: any ClipboardAccess
    /// Set by the task loop for a model step: a press whose live title holds a guarded verb the goal did not name and
    /// the user did not confirm fails the step (`pressRefusal`). Nil for spoken commands, macros and packs.
    public var pressGuard: PressGuard?
    /// Every `.skill` action runs through this, behind `SkillGuard` (plan S1).
    public let skills: SkillRunner
    /// `task-bench` turns it on for an assistant scenario's model steps: `BenchFence` decides each action, so only a
    /// skill (behind `SkillRunner.bench`) can send.
    public var benchFence = false
    /// Who answers a skill's spoken yes or draft: set by the task loop around a step, like `pressGuard`. Nil (a spoken
    /// command, a macro) refuses a skill that needs one.
    public weak var skillConsent: (any SkillConsent)?
    /// The draft card (plan C4): the one consent surface, shared by the task loop and the pipeline. Its edits use this
    /// executor's rewriter, so they follow the backend in effect.
    public private(set) lazy var draftCard = DraftCardConsent(overlay: overlay, attention: config.attentionGate,
                                                              rewriter: { [weak self] in self?.draftRewriter })
    /// The answer panel (plan C6), shared by the local answer step and the Claude agent's `answer` tool.
    public private(set) lazy var answerPanel = AnswerPanel(overlay: overlay)
    /// `privateCompose` (plan L6): set by a Claude task's runner for its run. Private skill reads and the clipboard
    /// then reach the task's readings only as `PrivateCompose.standIn`; a reported message goes to `localCompose`.
    public var keepsPrivateReads = false
    /// Writes and sends a reported message on the local model (the pipeline's writer flow), from the user's words.
    public var localCompose: (@MainActor (SkillCall, String) async -> SkillResult)?
    /// Answers the user's question from a private read on the local model; true when an answer was shown.
    public var localAnswer: (@MainActor (SkillCall, SkillResult, String) async -> Bool)?
    /// The agent harness (plan A2) collects what each call read, for its own `tool_result`; off, nothing is kept.
    public var collectsCallData = false
    /// What was read since the last `takeCallData()`, while `collectsCallData` is on.
    public private(set) var callData: [CallData] = []
    /// The agent harness's recipient step (plan A2): a skill call that names a person is checked against the user's
    /// words and resolved to one handle before it runs, or refused with the line. Nil (the classic loop, the pipeline)
    /// runs the call as given.
    var resolveRecipient: (@MainActor (SkillCall, _ said: String) async -> Result<SkillCall, ActionFailure>)?
    /// Each skill run since the last `takeSkillResults()`, in order: what L3 and L4 feed into the next call.
    public private(set) var skillResults: [(skill: String, result: SkillResult)] = []
    public var onModeChange: ((Mode) -> Void)?
    /// Called when `.setSpokenFeedback` runs.
    public var onSpokenFeedbackChange: ((SpeakLevel) -> Void)?
    /// Called when `.adjustLook` runs (plan U3).
    public var onLookChange: ((LookChange) -> Void)?
    /// Says the selected text aloud whatever the spoken feedback level (NH-399); false when it could not be said.
    public var onReadAloud: ((String) -> Bool)?
    /// How long the pointer glides to a target, in ms: `pointerGlideMs`, changed live by the pointer speed (plan U3).
    public lazy var pointerGlideMs: Int = config.pointerGlideMs
    private let frontTimeout: Duration
    private let audio: any AudioOutputProbing
    private let mediaPoll: Duration
    private let volume: any VolumeControlling
    let system: any SystemControlling
    /// How long a window gets to leave full screen after Escape before the window chord is pressed.
    private let fullScreenSettle: Duration
    /// The accessibility layer the media walk uses: one with a larger budget than `ax`, which does not reach a
    /// browser player's buttons. Nil walks with `ax`.
    private let mediaAX: (any ElementProviding)?
    /// How long a freshly exposed Chromium page tree gets to build before the one re-walk.
    private let exposureSettle: Duration
    /// How long an app that just came to the front may take to show a window (a cold launch on a loaded Mac).
    private let windowTimeout: Duration
    /// The clock the front-app and window waits read and poll on: the continuous clock in the app. Test hooks.
    var waitNow: @Sendable () -> ContinuousClock.Instant = { .now }
    var waitSleep: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    private var pressed: Set<MouseButton> = []
    /// True while a native drag holds the left button; a spoken stop must not release it mid-drag (the drag's own
    /// mouse-up, or its catch, does).
    var dragInFlight = false
    /// Label snapshot of the current LLM-derived batch; `.label(n)` resolves only against this.
    var labelSnapshot: [Int: UIElementInfo]?
    /// The `Tabs:` list the current batch was chosen from; tab and window numbers resolve only against this.
    private var tabSnapshot: TabListing?
    /// Where "next app" and "previous app" are in their walk through the open apps.
    var appCycle = AppCycle()
    /// The order tabs opened in (NH-235), fed by every tab read: the executor's, the pipeline's and a task's.
    private var tabArrivals = TabArrivals()
    /// Titles of the tabs that opened since `watchTabs` last handed them over.
    private var openedTabs: [String] = []
    /// Text the model asked to read (`read_*` actions) since the last `takeReadings()`.
    public private(set) var readings: [String] = []
    /// The element the last `findOnPage` scrolled into view, until `takeFound()`.
    public private(set) var found: UIElementInfo?
    /// Whether the last `editText` typed its `otherwise` words instead of editing: dictation, not an edit, so the
    /// dictation record ("scratch that") still matches the screen.
    public internal(set) var editTypedOtherwise = false
    /// Where files are found and how they open (NH-58).
    let files: any FileSource
    let fileOpener: any FileOpening
    /// Who is asking, for the current `execute`: only a spoken command may list several hits.
    var fileContext = FileContext.model
    /// The ranked hits a spoken "open file" found when several matched, until `takeFileOffer()`.
    var fileOffer: [FileHit]?
    /// Rewrites ask this; nil when the model is off (the failure text then says what to do). See `useRewriter`.
    var rewriter: (any TextRewriting)?
    /// The draft card's edits: `rewriter`'s backend, but the local model with `privateCompose` (plan L6).
    var draftRewriter: (any TextRewriting)?
    var rewriteUnavailable = ActionExecutor.rewriteNeedsModel
    /// Called when a rewrite's request goes out, so the pipeline can show "rewriting…".
    var onRewriteStart: (() -> Void)?
    /// What the last rewrite changed, until `takeRewrite()`.
    var rewriteReport: RewriteReport?
    /// The app (and element) keyboard actions are aimed at: read when `execute` starts and by the first keyboard action
    /// after one that may bring another app forward on purpose (which clears it). See `focusFailure()`.
    private var aim: FocusSnapshot?
    /// Reads the user's own input clocks: while a task runs (`watchingForTakeover`), and before a spoken lookup serves the
    /// kept read (NH-204). Nil (tests, the CLI) never watches.
    let hardware: (any HardwareInputReading)?
    /// The walker the task loop observes with: the step's labels carry its ids, so a label click is rechecked through
    /// it. Nil: label clicks are not rechecked.
    private let labelWalker: (any ElementProviding)?
    /// The frontmost app's Accessibility notices (NH-200); nil: every spoken lookup walks (NH-204).
    let watcher: (any ScreenWatching)?
    /// `ax`'s last walk for a spoken lookup, kept while `KeptRead` says nothing can have changed it (NH-204). It is
    /// always `ax`'s last walk, so its ids are the ones `ax.recheck` knows: every other walk of `ax` drops it first.
    var keptRead: KeptLookup? { didSet { onKeptRead?(keptRead) } }
    /// Told each time `keptRead` changes, so the endpoint's known targets follow it (NH-218).
    var onKeptRead: ((KeptLookup?) -> Void)?

    public init(input: any InputSynthesizing, ax: any ElementProviding, overlay: any OverlayPresenting,
                config: AppConfig, frontTimeout: Duration = .seconds(1.5), windowTimeout: Duration = .seconds(6),
                harness: (any DesktopHarness)? = nil, clipboard: any ClipboardAccess = PasteboardClipboard(),
                audio: any AudioOutputProbing = AudioOutputProbe(), mediaPoll: Duration = .milliseconds(500),
                mediaAX: (any ElementProviding)? = nil, exposureSettle: Duration = .milliseconds(600),
                menus: any MenuReading = AXMenuReader(), volume: any VolumeControlling = CoreAudioVolume(),
                fullScreenSettle: Duration = .milliseconds(800), system: any SystemControlling = MacSystemControl(),
                files: any FileSource = SpotlightFileSource(), fileOpener: any FileOpening = WorkspaceFileOpener(),
                hardware: (any HardwareInputReading)? = nil, labelWalker: (any ElementProviding)? = nil,
                watcher: (any ScreenWatching)? = nil, skills: SkillRunner? = nil) {
        self.skills = skills ?? SkillRunner(policy: config.skillPolicy)
        self.watcher = watcher
        self.hardware = hardware
        self.labelWalker = labelWalker
        self.system = system
        self.files = files
        self.fileOpener = fileOpener
        self.fullScreenSettle = fullScreenSettle
        self.menus = menus
        self.volume = volume
        self.audio = audio
        self.mediaAX = mediaAX
        self.mediaPoll = mediaPoll
        self.frontTimeout = frontTimeout
        self.exposureSettle = exposureSettle
        self.windowTimeout = windowTimeout
        self.input = input
        self.ax = ax
        self.overlay = overlay
        self.config = config
        self.harness = harness
        self.clipboard = clipboard
        self.skills.actions = self
    }

    /// The readings collected so far; the task loop moves them into the next observation.
    public func takeReadings() -> [String] {
        defer { readings = [] }
        return readings
    }

    /// The element a find just scrolled to; the task loop lists it first in the next observation.
    public func takeFound() -> UIElementInfo? {
        defer { found = nil }
        return found
    }

    public func takeCallData() -> [CallData] {
        defer { callData = [] }
        return callData
    }

    public func takeSkillResults() -> [(skill: String, result: SkillResult)] {
        defer { skillResults = [] }
        return skillResults
    }

    /// A skill call in a Claude task with `privateCompose` on (plan L6). A reported message is written and sent by the
    /// local writer; a private read runs here and Claude reads only a stand-in (or, for a question, the local model
    /// answers on the panel). Anything else runs as usual. Returns the failure line, as `run` does.
    func runPrivately(_ call: SkillCall) async -> String? {
        let said = pressGuard?.goal ?? ""
        if PrivateCompose.composesLocally(call) {
            guard let localCompose else { return PrivateCompose.noWriterLine }
            let result = await localCompose(call, said)
            skillResults.append((call.name, result))
            switch result {
            case .done(let line), .value(_, let line): addResult(line); return nil
            case .needsChoice(let line, _), .failed(let line): return line
            }
        }
        let result = await skills.run(call, consent: skillConsent, said: said)
        skillResults.append((call.name, result))
        guard PrivateCompose.isPrivate(call) else {
            switch result {
            case .done: return nil
            case .value(let data, let line):
                addReading(call.name, Self.readingText(data, line: line), data: .skill(call.name, result)); return nil
            case .needsChoice(let line, _), .failed(let line): return line
            }
        }
        switch result {
        case .done: return nil
        case .value:
            let answered = await localAnswer?(call, result, said) ?? false
            addResult(PrivateCompose.standIn(for: call, answered: answered))
            return nil
        // A choice names the people or items found: Claude hears only that there was more than one.
        case .needsChoice: return PrivateCompose.choiceLine
        case .failed(let line): return line
        }
    }

    /// A result the model reads as it is ("opened a file"), with no label.
    func addResult(_ text: String) {
        readings.append(text)
        if collectsCallData { callData.append(.note(text)) }
    }

    /// A skill's data as one reading for the task loop; `SkillResult.promptBlock` is the full form for later prompts.
    static func readingText(_ data: SkillData, line: String) -> String {
        let items: [String]
        switch data {
        case .text(let t): items = [t]
        case .list(let l): items = l
        case .candidates(let c): items = c.enumerated().map { "\($0 + 1). \($1.label)" }
        case .turns(let t): items = t.map { "\($0.speaker): \($0.text)" }
        }
        return ([line] + items).joined(separator: " | ")
    }

    /// `data` is the call's full result for the agent harness, when it is more than the reading.
    func addReading(_ label: String, _ text: String, data: CallData? = nil) {
        // A label can come from the page (an element's title), so it can never spell the page reading's `page: `
        // prefix: colons go, and a bare "page" is renamed.
        var safe = label.replacingOccurrences(of: ":", with: " ").trimmingCharacters(in: .whitespaces)
        if safe.lowercased() == PageText.readingLabel { safe = "\(safe) value" }
        readings.append(String("\(safe): \(text)".prefix(Self.readingLimit)))
        if collectsCallData { callData.append(data ?? .reading("\(safe): \(text)")) }
    }

    /// The page reading, the only long one. Only code calls this, so page content can't choose the long limit.
    func addPageReading(_ text: String) {
        readings.append(String("\(PageText.readingLabel): \(text)".prefix(PageText.limit)))
        if collectsCallData { callData.append(.reading("\(PageText.readingLabel): \(text)")) }
    }

    /// Executes in order; stops at the first failure. Returns the failure message if any (the caller shows it on
    /// the prompt's row). Any mouse button pressed by this call is released before a failure is returned.
    /// Returns `cancelled` when the calling task is cancelled before an action.
    @discardableResult
    public func execute(_ actions: [Action], labels: [Int: UIElementInfo]? = nil, tabs: TabListing? = nil,
                        files context: FileContext = .model) async -> String? {
        pressed = []
        editTypedOtherwise = false
        fileContext = context
        fileOffer = nil
        labelSnapshot = labels
        tabSnapshot = tabs
        aim = ax.focusSnapshot()
        // The aim is this batch's: an action run later outside a batch (an adapted skill) takes a fresh one.
        defer { labelSnapshot = nil; tabSnapshot = nil; aim = nil }
        for (i, action) in actions.enumerated() {
            // A cancelled task (stop phrase, pause) must not keep acting, e.g. after an interrupted `wait`.
            if Task.isCancelled {
                if !pressed.isEmpty { input.releaseAll() }
                pressed = []
                return Self.cancelled
            }
            // A found element is the next observation's number 1 only when the find was the step's last act: anything
            // after it may have changed the page.
            if case .findOnPage = action {} else { found = nil }
            let message = await run(action, isLast: i == actions.count - 1)
            if !KeptRead.stands(after: action) { keptRead = nil }
            if let message {
                if !pressed.isEmpty { input.releaseAll() }
                pressed = []
                return message
            }
            if Self.mayChangeFront(action) { aim = nil }
        }
        return nil
    }

    /// Keyboard actions: the app in front is checked before each one (`focusFailure`).
    private static func usesKeyboard(_ action: Action) -> Bool {
        switch action {
        case .typeText, .pressKey, .search, .searchSite, .goToTab, .editText, .rewriteText, .media: true
        default: false
        }
    }

    /// Actions that may bring another app or window forward on purpose, a moment after they return (a click on the Dock,
    /// command-tab, Return in a launcher): the next keyboard action takes a new aim instead of checking the old one.
    private static func mayChangeFront(_ action: Action) -> Bool {
        switch action {
        case .pressKey, .click, .openApp, .openFile, .openURL, .searchSite, .system, .pressMouse, .releaseMouse, .moveWindow,
             .selectTab, .goToTab, .closeTab, .closeWindow, .closeOtherTabs,
             .setValue, .typeInto, .clearField, .selectOption, .setChecked, .setExpanded, .focusElement, .scrollTo,
             .scrollIn, .drag, .clickIn, .menuItem, .closeApp, .windowAction, .clipboardSet, .readClipboard,
             .readValue, .readNotifications, .dismissNotifications, .waitFor: true
        default: false
        }
    }

    /// The step's failure when another app came to the front since the aim was taken; takes the aim when there is none.
    private func focusFailure() -> String? {
        let now = ax.focusSnapshot()
        guard let aimed = aim else { aim = now; return nil }
        return FocusCheck.failure(aimed: aimed, now: now, checkElement: false)
    }

    /// Types `text` in pieces. Between pieces it stops on a cancel (a spoken stop, a takeover) already requested and
    /// checks that the same app and element still have the focus; once a check fails nothing more is typed. A piece
    /// with a Return or Tab may move the focus on purpose (the next field, a new block), so the element is read anew.
    func typeWatched(_ text: String) async throws -> String? {
        var expected = ax.focusSnapshot()
        var movesFocus = false
        for (i, piece) in TextChunker.chunks(text, maxUTF16: Self.typingPiece).enumerated() {
            if i > 0 {
                await Task.yield()
                if Task.isCancelled { return Self.cancelled }
                let now = ax.focusSnapshot()
                if movesFocus { expected.element = now.element }
                if let failure = FocusCheck.failure(aimed: expected, now: now, checkElement: true) { return failure }
            }
            try input.type(piece)
            movesFocus = piece.contains { $0.isNewline || $0 == "\t" }
        }
        return nil
    }

    /// Runs a task's `body` while watching for the user's own key presses, clicks, scrolls and pointer moves (no event
    /// tap: see `UserTakeoverWatch`). The first one calls `stop`; once `body` returns, the prompt's row `id` says the user
    /// took over. With `stopOnUserInput` off, or no hardware reader, `body` just runs.
    /// While the task runs, only the task loop moves the screen watcher's subscription (NH-204): the command-mode
    /// follower holds off, so a step's settle is judged on the app it acted in, as in NH-200.
    public func watchingForTakeover<T>(row id: Int, text: String, stop: @escaping @MainActor () -> Void,
                                       _ body: () async -> T) async -> T {
        watcher?.holdFollowing(true)
        defer { watcher?.holdFollowing(false) }
        guard config.stopOnUserInput, let hardware else { return await body() }
        let input = self.input
        let watch = UserTakeoverWatch(reader: hardware, own: { input.ownInput() })
        // As a spoken stop does: a button a step left held is let go.
        watch.start(onTakeover: { [weak self] in self?.releaseHeldButton(); stop() })
        let result = await body()
        if let reason = watch.finish() {
            PipelineLog.info("takeover: \(reason.rawValue)")
            overlay.report(id, text: text, status: .stopped(UserTakeover.tookOver))
        }
        return result
    }

    /// agent-desktop's action. One that can post input does so from agent-desktop's own process, so the takeover watch
    /// is told that input is NoHands's; the rest (waits, windows, the clipboard) leave the watch seeing everything.
    func act(_ harness: any DesktopHarness, _ command: DesktopCommand) async -> HarnessActionResult {
        guard Self.postsInput(command) else { return await harness.act(command) }
        let start = ProcessInfo.processInfo.systemUptime
        input.recordOwn(.delegating)
        let result = await harness.act(command)
        input.recordOwn(.delegated(start: start, at: input.currentMouseLocation()))
        return result
    }

    /// agent-desktop commands that may post keyboard or mouse events (an element act can fall back to a real click).
    nonisolated static func postsInput(_ command: DesktopCommand) -> Bool {
        switch command {
        case .click, .type, .setValue, .clear, .select, .check, .toggle, .expand, .focus, .scrollTo, .scroll, .drag,
             .dismissAllNotifications: true
        default: false
        }
    }

    /// A click whose element is not known from the walk: at a point, at the cursor, or on a grid cell.
    nonisolated static func isPointLike(_ target: ClickTarget, overlay: OverlayState) -> Bool {
        switch target {
        case .point, .cursor: return true
        case .numbered: if case .grid = overlay { return true } else { return false }
        case .label, .element: return false
        }
    }

    /// A drag end whose element is not known from the walk: a point, an offset, a grid cell or the screen's centre.
    nonisolated static func isPointLike(_ target: MoveTarget, overlay: OverlayState) -> Bool {
        switch target {
        case .point, .relative, .screenCenter: return true
        case .numbered: if case .grid = overlay { return true } else { return false }
        case .label, .element: return false
        }
    }

    /// The step's failure when `title`, read just before a press, names a guarded verb nobody allowed or confirmed.
    /// A press on a known element (a label or name) is judged by the point-click rule on its title too, so a button
    /// titled "Close Tab" pressed by number is refused as when it is clicked by point (NH-217).
    func pressRefusal(title: String?) -> String? {
        guard let pressGuard else { return nil }
        let known = PointHit.element(HitElement(role: "AXButton", title: title))
        switch PointClickGuard.verdict([[known]], goal: pressGuard.goal, confirmed: pressGuard.confirmed, pointLike: false) {
        case .run: return nil
        case .refuse(let why): return why
        case .ask(let verbs): return "\(verbs) not confirmed, look again"
        }
    }

    /// The same for a press at `point` whose element is not known from the walk.
    func pressRefusal(at point: CGPoint, pointLike: Bool) -> String? { pressRefusal(nil, at: point, pointLike: pointLike) }

    /// The one press check (NH-222), by the point-click rule (`PointClickGuard`) on what the press lands on: a window or
    /// tab control the goal did not ask for, or a guarded title nobody confirmed. `known`: the listed element pressed by
    /// label or name (AXPress, an agent-desktop ref, a click fallback), judged by its role, subrole and title. `point`:
    /// where a click goes, hit-tested now; with none, a known button whose subrole is unknown is hit-tested at its centre
    /// (`PointClickGuard.hits`). `pointLike`: a click at a point, the cursor or a grid cell, a drag's end or a release,
    /// where a point nothing can be read at is refused too. Reads nothing outside a model step.
    func pressRefusal(_ known: UIElementInfo?, at point: CGPoint?, pointLike: Bool) -> String? {
        guard let pressGuard else { return nil }
        let ax = self.ax
        let hits = PointClickGuard.hits(known: known, at: point, hitTest: ax.hitTest(at:))
        switch PointClickGuard.verdict([hits], goal: pressGuard.goal, confirmed: pressGuard.confirmed, pointLike: pointLike) {
        case .run: return nil
        case .refuse(let why): return why
        case .ask(let verbs): return "\(verbs) not confirmed, look again"
        }
    }

    /// A pointer move while a button is held is a drag: any release (a stop, `releaseAll`) lands at `point`, so it gets
    /// the press check there first (NH-222). nil when no button is held.
    func heldMoveRefusal(_ known: UIElementInfo?, at point: CGPoint, pointLike: Bool) -> String? {
        guard pressGuard != nil, !pressed.isEmpty || input.isHoldingButton() else { return nil }
        return pressRefusal(known, at: point, pointLike: pointLike)
    }

    /// The listed element a click or move by label, badge number or name means, for the press check; nil for a point.
    func knownElement(_ target: MoveTarget, named: [UIElementInfo]?) -> UIElementInfo? {
        switch target {
        case .label(let n): return labelSnapshot?[n]
        case .numbered(let n): if case .labels(let shown) = overlay.state { return shown[n] } else { return nil }
        case .element(let name): return TargetResolver.lookup(name, in: named ?? labelSnapshot.map { Array($0.values) } ?? [],
                                                              labels: labelSnapshot).element
        case .point, .relative, .screenCenter: return nil
        }
    }

    func knownElement(_ target: ClickTarget, named: [UIElementInfo]?) -> UIElementInfo? {
        switch target {
        case .label(let n): return knownElement(MoveTarget.label(n), named: named)
        case .numbered(let n): return knownElement(MoveTarget.numbered(n), named: named)
        case .element(let name): return knownElement(MoveTarget.element(named: name), named: named)
        case .point, .cursor: return nil
        }
    }

    func run(_ action: Action, isLast: Bool) async -> String? {
        if benchFence, let why = BenchFence.refusal(action, front: ax.focusSnapshot().app) { return why }
        do {
            if Self.usesKeyboard(action), let failure = focusFailure() { return failure }
            switch action {
            case .typeText(let text):
                guard text.count <= Self.maxTypedCharacters else { return "text too long" }
                if let failure = try await typeWatched(text) { return failure }
                hideStaleOverlay()
            case .pressKey(let chord):
                // Return, and Space without modifiers, press the focused button.
                if pressGuard != nil, chord.key == .return || (chord.key == .space && chord.modifiers.isEmpty),
                   let refusal = pressRefusal(title: ax.focusedElementTitle()) { return refusal }
                try input.press(chord)
                hideStaleOverlay()
            case .click(let target, let button, let count):
                guard (1...3).contains(count) else { return "bad click count" }
                var target = target
                var named: [UIElementInfo]?
                var fromKept = false
                if case .element(let name) = target {
                    (named, fromKept) = await lookupElements()
                    if Task.isCancelled { return Self.cancelled }
                    // An exact title wins; a position ("first video") that maps to a shown label clicks as that label.
                    if LabelAssigner.find(exactly: name, in: named ?? []) == nil, let shown = labelSnapshot,
                       let n = OrdinalTarget.parse(name)?.label(in: shown) { target = .label(n) }
                }
                // A numbered element with a ref is clicked semantically; a point click is the fallback.
                if case .label(let n) = target, let e = labelSnapshot?[n], let ref = e.ref, let harness {
                    if let refusal = pressRefusal(e, at: nil, pointLike: false) { return refusal }
                    switch await act(harness, .click(ref: ref, button: button, count: count)) {
                    case .delivered: hideStaleOverlay(); return nil
                    case .failed(let m): return m
                    case .elementChanged: return Self.elementChanged
                    case .notDelivered(let m):
                        guard e.frame != .zero else { return m }
                    }
                }
                let usedOverlay: Bool
                if case .numbered = target { usedOverlay = overlay.state != .none } else { usedOverlay = false }
                if named == nil { named = await namedElements(for: target) }
                if Task.isCancelled { return Self.cancelled }   // a spoken stop during the settle wait must not click
                let screens = ax.screenRectsCG()
                var resolution = resolveClick(target, elements: named)
                var checked = clickCheck(target, resolution, named: named, button: button, count: count, screens: screens,
                                         pressFirst: config.pressFirst)
                // A name found on the kept read is clicked only when the recheck confirms it live; on any doubt, read again.
                if fromKept, case .element = target, KeptRead.mustReadAgain(checked?.choice) {
                    PipelineLog.info("lookup: kept read not confirmed, reading again")
                    named = await freshElements()
                    if Task.isCancelled { return Self.cancelled }
                    resolution = resolveClick(target, elements: named)
                    checked = clickCheck(target, resolution, named: named, button: button, count: count, screens: screens,
                                         pressFirst: config.pressFirst)
                }
                switch resolution {
                case .failure(let m): return m
                case .point(let p):
                    var at = p
                    if let c = checked {
                        switch c.choice {
                        case .fail(let m): return m
                        case .click(let live): at = live
                        case .press:
                            if let refusal = pressRefusal(c.element, at: nil, pointLike: false) { return refusal }
                            if c.provider.pressElement(c.element, allowMoved: ClickCheck.mayFollowMove(c.element, among: c.seen)) {
                                if let live = c.check.live { overlay.markClick(at: CGPoint(x: live.midX, y: live.midY)) }
                                if usedOverlay { overlay.hide() }
                                return nil
                            }
                            // A failed press on an element in plain view (`pressFirst`) falls back to the pointer
                            // click it would have had; a covered one still fails.
                            guard case .click(let live) = ClickCheck.choose(c.check, title: c.element.title, button: button,
                                                                             count: count, screens: screens) else {
                                return ClickCheck.covered
                            }
                            at = live
                        }
                    }
                    let known = checked?.element ?? knownElement(target, named: named)
                    if let refusal = pressRefusal(known, at: at, pointLike: Self.isPointLike(target, overlay: overlay.state)) { return refusal }
                    overlay.markClick(at: at)
                    try await input.visibleClick(at: at, button: button, count: count, glideMs: pointerGlideMs,
                                                 holdMs: Self.clickHoldMs)
                    if usedOverlay { overlay.hide() }
                }
            case .pressMouse(let b):
                guard let at = input.currentMouseLocation() else { return Self.pointerUnknown }
                // Checked before the button goes down: any release (a stop, a failure, `releaseAll`) completes the press.
                if let refusal = pressRefusal(at: at, pointLike: true) { return refusal }
                try input.mouseDown(b, at: at)
                pressed.insert(b)
            case .releaseMouse(let b):
                guard let at = input.currentMouseLocation() else { return Self.pointerUnknown }
                if let refusal = pressRefusal(at: at, pointLike: true) { return refusal }
                try input.mouseUp(b, at: at)
                pressed.remove(b)
            case .moveCursor(let target):
                let named = await namedElements(for: target)
                if Task.isCancelled { return Self.cancelled }
                switch resolveMove(target, elements: named) {
                case .failure(let m): return m
                case .point(let p):
                    if let refusal = heldMoveRefusal(knownElement(target, named: named), at: p,
                                                     pointLike: Self.isPointLike(target, overlay: overlay.state)) { return refusal }
                    try await input.glide(to: p, durationMs: pointerGlideMs)
                }
            case .scroll(let direction, let amount):
                guard (1...100).contains(amount) else { return "bad scroll amount" }
                // A model step's scroll goes to the focused window even when the pointer was left outside it (never while
                // a button is held: the move would drag). A spoken scroll stays where the user put the pointer.
                if pressGuard != nil, !input.isHoldingButton(),
                   let inside = ScrollAim.point(pointer: input.currentMouseLocation(), window: ax.focusedWindowFrame()) {
                    try await input.glide(to: inside, durationMs: pointerGlideMs)
                }
                try input.scroll(direction, lines: amount)
                hideStaleOverlay()
            case .showGrid:
                guard let at = input.currentMouseLocation() else { return Self.pointerUnknown }
                let bounds = overlay.screenBoundsCG(containing: at)
                overlay.showGrid(GridModel(bounds: bounds, columns: config.gridColumns, rows: config.gridRows))
            case .zoomGrid(let n):
                guard case .grid(let g) = overlay.state else { return "no grid shown" }
                guard let zoomed = g.zoomed(into: n) else { return "no cell \(n)" }
                overlay.showGrid(zoomed)
            case .showLabels:
                let shown = await lookupElements().elements
                if Task.isCancelled { return Self.cancelled }
                overlay.showLabels(LabelAssigner.assign(shown))
            case .hideOverlay:
                overlay.hide()
            case .setMode(let mode):
                onModeChange?(mode)
            case .setSpokenFeedback(let level):
                onSpokenFeedbackChange?(level)
            case .adjustLook(let change):
                onLookChange?(change)
            case .openApp(let name):
                guard ax.activate(appNamed: name) else { return "no app named \(name)" }
                hideStaleOverlay()
                if let failure = await waitReady(name, moreActionsFollow: !isLast) { return failure }
            case .openFile(let request):
                if let failure = await openFile(request) { return failure }
                hideStaleOverlay()
            case .openURL(let url, let app):
                if let failure = await openURLAction(url, app: app, isLast: isLast) { return failure }
            case .moveWindow(let placement):
                guard let current = ax.focusedWindowFrame() else { return "no window to move" }
                guard let screen = Self.screen(holding: current, among: ax.visibleScreenRectsCG()) else { return "no screen" }
                let target = placement.frame(in: screen, current: current)
                guard ax.setFocusedWindowFrame(target) else { return "couldn't move window" }
                hideStaleOverlay()
            case .search(let query):
                guard query.count <= Self.maxTypedCharacters else { return "text too long" }
                if let failure = try search(query) { return failure }
                hideStaleOverlay()
            case .searchSite(let query, let site):
                guard query.count <= Self.maxTypedCharacters else { return "text too long" }
                guard let typed = SiteSearch.typable(query) else { return "can't search for that" }
                if let host = ax.webURL().flatMap({ URL(string: $0)?.host }), SiteSearch.isOn(site: site, host: host) {
                    if let failure = try search(typed, site: site) { return failure }
                    hideStaleOverlay()
                } else {
                    guard let url = SiteSearch.url(host: site, query: typed) else { return "can't search for that" }
                    PipelineLog.info("search: route=openURL site=\(site) (site not in front)")
                    if let failure = await openURLAction(url, app: nil, isLast: isLast) { return failure }
                }
            case .wait(let ms):
                try? await Task.sleep(for: .milliseconds(ms))
            case .checkMedia:
                addReading("Media", await mediaState().rawValue)
            case .findOnPage(let words, let movePointer):
                if let failure = try await findOnPage(words, movePointer: movePointer) { return failure }
                hideStaleOverlay()
            case .ignore, .look:
                break
            case .skill(var call):
                // The agent harness resolves a spoken recipient first (plan A2). A reported message under
                // `privateCompose` goes to the local writer, which resolves it itself: never twice.
                if let resolveRecipient, Writer.needsRecipient(call), !(keepsPrivateReads && PrivateCompose.composesLocally(call)) {
                    switch await resolveRecipient(call, pressGuard?.goal ?? "") {
                    case .success(let resolved): call = resolved
                    case .failure(let f): return f.line
                    }
                }
                if keepsPrivateReads {
                    if let failure = await runPrivately(call) { return failure }
                    break
                }
                // A model step's goal is the user's words for the call (a shortcut runs unasked only if they named it).
                let result = await skills.run(call, consent: skillConsent, said: pressGuard?.goal)
                skillResults.append((call.name, result))
                switch result {
                case .done: break
                // Data for the task loop's next observation; the builder sanitizes every reading (`screenText`).
                case .value(let data, let line): addReading(call.name, Self.readingText(data, line: line), data: .skill(call.name, result))
                case .needsChoice(let line, _), .failed(let line): return line
                }
            case .readPage:
                if let failure = await readPage() { return failure }
            case .closeTab(let n):
                guard let tab = tabSnapshot?.tab(n) else { return "no tab \(n)" }
                if let failure = try await closeTab(id: tab.id) { return failure }
            case .closeWindow(let n):
                guard let window = tabSnapshot?.window(n) else { return "no window \(n)" }
                if let failure = Self.failure(ax.closeBrowserWindow(id: window.id), gone: "window already closed",
                                              noControl: "can't close that window") { return failure }
            case .selectTab(let n):
                guard let tab = tabSnapshot?.tab(n) else { return "no tab \(n)" }
                if let failure = Self.failure(ax.selectBrowserTab(id: tab.id), gone: "tab already closed",
                                              noControl: "can't select that tab") { return failure }
            case .goToTab(let target):
                if let failure = try await goToTab(target) { return failure }
            case .closeOtherTabs:
                if let failure = closeOtherTabs() { return failure }
            case .listTabs:
                if let failure = await listTabs() { return failure }
            case .editText(let edit, let otherwise):
                if let failure = try await editText(edit, otherwise: otherwise) { return failure }
            case .rewriteText(let how):
                if let failure = try await rewriteText(how) { return failure }
            case .readSelection:
                if let failure = await readSelection() { return failure }
            case .media(let command):
                if let failure = try await runMedia(command) { return failure }
                hideStaleOverlay()
            case .volume(let change):
                if let failure = changeVolume(change) { return failure }
            case .system(let command):
                if let failure = await runSystem(command) { return failure }
                hideStaleOverlay()
            case .setValue, .typeInto, .clearField, .selectOption, .setChecked, .setExpanded, .focusElement, .scrollTo,
                 .scrollIn, .drag, .clickIn, .menuItem, .closeApp, .windowAction, .clipboardSet, .readClipboard,
                 .readValue, .readNotifications, .dismissNotifications, .waitFor:
                if let failure = try await runHarnessAction(action) { return failure }
                hideStaleOverlay()
            }
            return nil
        } catch let e as Unresolved {
            return e.message
        } catch let e as PressRefused {
            return e.reason
        } catch is HarnessOnly {
            return Self.needsHarness
        } catch is CancellationError {
            return Self.cancelled   // a stop during a glide
        } catch {
            return "couldn't post input event"
        }
    }

    static let noBrowser = Misread.noBrowser
    static let noNewTab = "no new tab to go to: say list tabs"
    /// How long after a command the tab strip is read: a tab the command opened is there by then, with its title.
    static let tabWatchDelay: Duration = .milliseconds(600)

    /// Notes one read of a browser's windows (NH-235): which tabs opened since the read before.
    func sawTabs(_ windows: [BrowserWindow]) {
        let opened = tabArrivals.see(windows, now: .now).map { $0.title.isEmpty ? "untitled" : $0.title }
        openedTabs = Array((openedTabs + opened).suffix(RecentMemory.tabLimit))
    }

    /// Reads the front browser's tabs in the background after `delay` (nothing when no browser is in front by then),
    /// then hands `opened` the titles of the tabs that opened since the last call, a task's reads included. Titles
    /// are page text: for the model request only, never a log.
    func watchTabs(after delay: Duration = ActionExecutor.tabWatchDelay, opened: @escaping @MainActor ([String]) -> Void = { _ in }) {
        let ax = self.ax
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            let read = await Task.detached { ax.browserWindows() }.value
            guard let self else { return }
            if let read { self.sawTabs(read.windows) }
            let titles = self.openedTabs
            self.openedTabs = []
            if !titles.isEmpty { opened(titles) }
        }
    }

    /// The front window of the front browser and its tabs in strip order, read off the main actor (the read can take its
    /// whole budget). nil when the front app is not a browser. Tab titles are page text: callers show them on the
    /// board only, never in a log.
    private func readFrontTabs() async -> (app: String, window: BrowserWindow?)? {
        let ax = self.ax
        guard let read = await Task.detached(operation: { ax.browserWindows() }).value else { return nil }
        sawTabs(read.windows)
        return (read.app, read.windows.first(where: \.front) ?? read.windows.first)
    }

    /// "tab 3", "last tab", "switch to the YouTube tab": a number from 1 to 8 and "last" press command-1 to command-9
    /// (no read, works in Firefox); the rest read the strip and press the tab. Only in a browser, so "tab 3" never
    /// presses command-3 in Finder or Xcode.
    private func goToTab(_ target: TabTarget) async throws -> String? {
        // "open the new tab" is the new-tab key when it can't mean a tab that just opened (NH-235): outside a browser,
        // with a hidden strip, or when none opened.
        var otherwise: KeyChord?
        if case .newest(let chord) = target { otherwise = chord }
        func press(_ chord: KeyChord) throws -> String? {
            try input.press(chord)
            hideStaleOverlay()
            return nil
        }
        guard ax.frontmostIsBrowser() else { return try otherwise.map(press) ?? Self.noBrowser }
        if let chord = TabMatch.chord(for: target) { return try press(chord) }
        guard let (app, window) = await readFrontTabs() else { return Self.noBrowser }
        // A spoken stop during the read must not let the press go out.
        if Task.isCancelled { return Self.cancelled }
        guard let window, !window.tabs.isEmpty else { return try otherwise.map(press) ?? "can't read the tabs in \(app)" }
        let tabs = window.tabs
        let index: Int
        switch target {
        case .newest:
            let since = otherwise == nil ? nil : ContinuousClock.now - TabArrivals.fresh
            guard let match = tabArrivals.newest(in: tabs, since: since) else { return try otherwise.map(press) ?? Self.noNewTab }
            index = match
        case .number(let n):
            guard n <= tabs.count else { return window.complete ? "only \(tabs.count) tab\(tabs.count == 1 ? "" : "s")" : "can't read that far in \(app)" }
            index = n - 1
        case .named(let words):
            guard let match = TabMatch.best(words, in: tabs) else { return "no tab called \(words)" }
            index = match
        case .last:
            index = tabs.count - 1
        }
        if let failure = Self.failure(ax.selectBrowserTab(id: tabs[index].id), gone: "tab already closed",
                                      noControl: "can't select that tab") { return failure }
        hideStaleOverlay()
        return nil
    }

    /// "close the other tabs": the browser's own Close Other Tabs menu item, exact title only. A browser with no such
    /// item (Chrome keeps it in the tab's context menu) fails instead of closing tabs one by one.
    private func closeOtherTabs() -> String? {
        guard ax.frontmostIsBrowser() else { return Self.noBrowser }
        let title = "Close Other Tabs"
        switch pressMenuItem(title, exactOnly: true) {
        case .pressed: hideStaleOverlay(); return nil
        case .disabled: return "menu item \(title) is disabled"
        case .refused: return "couldn't press menu item \(title)"
        case .noMatch: return "no \(title) menu item in \(ax.frontmostAppName() ?? "this browser")"
        }
    }

    /// "list tabs": the front window's tabs as one line on the board.
    private func listTabs() async -> String? {
        switch await frontTabList() {
        case .failure(let f): return f.line
        case .success(let tabs): overlay.showHUD(TabMatch.listLine(tabs), duration: .seconds(6)); return nil
        }
    }

    /// The front browser window's tabs in strip order; "list tabs" and `browser.tab_list` both read them here.
    func frontTabList() async -> Result<[BrowserTab], ActionFailure> {
        guard ax.frontmostIsBrowser() else { return .failure(ActionFailure(Self.noBrowser)) }
        guard let (app, window) = await readFrontTabs() else { return .failure(ActionFailure(Self.noBrowser)) }
        if Task.isCancelled { return .failure(ActionFailure(Self.cancelled)) }
        guard let window, !window.tabs.isEmpty else { return .failure(ActionFailure("can't read the tabs in \(app)")) }
        return .success(window.tabs)
    }

    private static func failure(_ r: BrowserActionResult, gone: String, noControl: String) -> String? {
        switch r {
        case .done: nil
        case .gone: gone
        case .noControl: noControl
        case .failed(let m): m
        }
    }

    /// Closes a tab with its own close button; without one, selects it, checks it is now the selected tab in the
    /// front browser's focused window, and sends command-W. Naming the tab (not "the current one") and checking
    /// where it lives keeps a focus change between observing and acting from closing the wrong one: command-W
    /// closes whatever tab is selected in the focused window, not necessarily this tab's.
    private func closeTab(id: String) async throws -> String? {
        let gone = "tab already closed"
        switch ax.closeBrowserTab(id: id) {
        case .done: return nil
        case .gone: return gone
        case .failed(let m): return m
        case .noControl:
            guard ax.frontmostIsBrowser() else { return "browser not in front" }
            let cannot = "can't close that tab"
            guard ax.browserTabIsInFrontWindow(id: id) else { return cannot }
            if let failure = Self.failure(ax.selectBrowserTab(id: id), gone: gone, noControl: "can't select that tab") { return failure }
            try? await Task.sleep(for: .milliseconds(100))
            // A spoken stop during the pause must not let command-W go out.
            if Task.isCancelled { return Self.cancelled }
            guard ax.browserTabIsSelected(id: id) else { return "couldn't select that tab" }
            guard ax.browserTabIsInFrontWindow(id: id) else { return cannot }
            try input.press(KeyChord(.w, [.command]))
            return nil
        }
    }

    /// "pause", "next track", "skip ahead", "full screen video", "exit full screen": the route (YouTube's keys in a
    /// browser on YouTube, else a system key or the window chord) after the checks that stop a toggle doing the
    /// opposite. A command whose point is already met ("nothing is playing") shows a notice and presses nothing.
    private func runMedia(_ command: MediaCommand) async throws -> String? {
        switch command {
        case .pause, .play:
            let state = await mediaState()
            if Task.isCancelled { return Self.cancelled }
            if command == .pause, state != .playing { overlay.showHUD("nothing is playing"); return nil }
            if command == .play, state == .playing { overlay.showHUD("already playing"); return nil }
        default: break
        }
        let isBrowser = ax.frontmostIsBrowser()
        let host = isBrowser ? ax.webURL().flatMap { URL(string: $0)?.host } : nil
        switch MediaRoute.step(for: command, isBrowser: isBrowser, host: host) {
        case .siteKeys(let chords):
            if ax.focusedElementIsTextInput() {
                // A letter would be typed into the box: play and pause use the system key, the rest fail.
                switch command {
                case .play, .pause, .playPause: try input.pressMediaKey(.playPause); return nil
                default: return "a text box has focus: click the video first"
                }
            }
            for chord in chords {
                if Task.isCancelled { return Self.cancelled }
                try input.press(chord)
            }
        case .systemKey(let key): try input.pressMediaKey(key)
        case .windowFullScreen:
            if ax.focusedWindowIsFullScreen() == true { overlay.showHUD("already full screen"); return nil }
            try input.press(Self.windowFullScreen)
        case .exitFullScreen(let siteEscape):
            guard ax.focusedWindowIsFullScreen() == true else { overlay.showHUD("not in full screen"); return nil }
            guard siteEscape else { try input.press(Self.windowFullScreen); return nil }
            // Escape leaves a video's full screen but not the window's: if the window is still full screen, use the chord.
            try input.press(KeyChord(.escape))
            try? await Task.sleep(for: fullScreenSettle)
            if Task.isCancelled { return Self.cancelled }   // a spoken stop during the wait must not press the chord
            if ax.focusedWindowIsFullScreen() == true { try input.press(Self.windowFullScreen) }
        case .unsupported(let message): return message
        }
        return nil
    }

    private static let windowFullScreen = KeyChord(.f, [.command, .control])

    /// "volume 30 percent", "volume up", "mute": CoreAudio on the default output. Any level above 0 also unmutes, as the
    /// volume keys do. The notice shows the new level.
    private func changeVolume(_ change: VolumeChange) -> String? {
        do {
            if case .mute(let on) = change {
                try volume.setMuted(on)
                if on { overlay.showHUD("muted"); return nil }
            } else {
                guard let current = volume.level(), let target = VolumeMath.apply(change, current: current) else {
                    return VolumeError.noControl.description
                }
                try volume.setLevel(target)
                if target > 0 { try? volume.setMuted(false) }
            }
            overlay.showHUD(volume.level().map { "volume \($0)%" } ?? "unmuted")
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// Whether media plays in the front window now, from a native walk of its elements (never agent-desktop).
    /// The walk runs off the main actor (it can take its whole budget); screen rects are read here first.
    func mediaState() async -> MediaState {
        let provider = mediaAX ?? ax
        let audio = self.audio
        let screens = provider.screenRectsCG()
        return await Task.detached {
            MediaSignal.state(elements: provider.actionableElements(screens: screens), audioPlaying: audio.isPlaying)
        }.value
    }

    /// Polls `mediaState()` until it is `playing` (nil) or `timeoutMs` passes ("wait timed out"). Cancellation
    /// ends it at once.
    func waitForMediaPlaying(timeoutMs: Int) async -> String? {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while true {
            if Task.isCancelled { return Self.cancelled }
            if await mediaState() == .playing { return nil }
            let left = ContinuousClock.now.duration(to: deadline)
            if left <= .zero { return "wait timed out" }
            try? await Task.sleep(for: min(mediaPoll, left))
        }
    }

    var overlayShown: Bool { overlay.state != .none }
    var overlayState: OverlayState { overlay.state }
    func hideStaleOverlay() { if overlay.state != .none { overlay.hide() } }

    /// Open `url` in the named browser or the default one, then wait for it to come to the front when more
    /// actions follow. Returns the failure, or nil.
    private func openURLAction(_ url: URL, app: String?, isLast: Bool) async -> String? {
        guard let handler = ax.open(url: url, appNamed: app) else {
            return app.map { "no app named \($0)" } ?? "no browser for \(url.host ?? "that address")"
        }
        hideStaleOverlay()
        if !handler.isEmpty, let failure = await waitReady(handler, moreActionsFollow: !isLast) { return failure }
        return nil
    }

    /// "search for <query>": the frontmost window's own search box (a YouTube page's, Finder's) gets the query
    /// and Return; without one, a site with a known results page is navigated to it in the current tab; any
    /// other browser page searches from the address bar. Returns the failure for an app with nothing to search.
    /// `site` (a `SiteSearch.templates` key, from "search for X on <site>") only adds `site=` to the log line.
    private func search(_ query: String, site: String? = nil) throws -> String? {
        // One public log line per search naming the route and why earlier routes were skipped. The query is
        // never in it (transcripts are private); a thrown input error is logged as a warning naming the route.
        var route = "searchField"
        let siteLog = site.map { " site=\($0) (site open)" } ?? ""
        do {
            guard let typed = SiteSearch.typable(query) else { return "can't search for that" }
            // A field outside the focused window (scrolled out of view, another app's) is not clicked: Cmd-A and the
            // typing after it would land in whatever is there.
            if let box = ax.searchFieldFrame(),
               ax.focusedWindowFrame().map({ $0.contains(CGPoint(x: box.midX, y: box.midY)) }) ?? true {
                try input.click(at: CGPoint(x: box.midX, y: box.midY), button: .left, count: 1)
                try input.press(KeyChord(.a, [.command]))
                try input.type(typed)
                try input.press(KeyChord(.return))
                PipelineLog.info("search: route=searchField\(siteLog)")
                return nil
            }
            let pageURL = ax.webURL()
            if let host = pageURL.flatMap({ URL(string: $0)?.host }), let results = SiteSearch.url(host: host, query: typed) {
                route = "siteURL"
                try addressBar(results.absoluteString)
                PipelineLog.info("search: route=siteURL\(siteLog.isEmpty ? " (no search field, known site)" : siteLog)")
                return nil
            }
            guard pageURL != nil || ax.frontmostIsBrowser() else {
                PipelineLog.info("search: route=none (not a browser, no search field)")
                return "nothing to search in \(ax.frontmostAppName() ?? "the frontmost app")"
            }
            route = "addressBar"
            try addressBar(typed)
            PipelineLog.info("search: route=addressBar (no search field, no known site)")
            return nil
        } catch {
            PipelineLog.warning("search: route=\(route) failed to post input", detail: "\(error)")
            throw error
        }
    }

    private func addressBar(_ text: String) throws {
        try input.press(KeyChord(.l, [.command]))
        try input.type(text)
        try input.press(KeyChord(.return))
    }

    /// The screen a window belongs to: the one holding its centre, else the one it overlaps most, else the first.
    nonisolated static func screen(holding window: CGRect, among screens: [CGRect]) -> CGRect? {
        let centre = CGPoint(x: window.midX, y: window.midY)
        if let s = screens.first(where: { $0.contains(centre) }) { return s }
        let overlapping = screens.filter { $0.intersects(window) }
        func area(_ r: CGRect) -> CGFloat { let i = r.intersection(window); return i.width * i.height }
        if let s = overlapping.max(by: { area($0) < area($1) }) { return s }
        return screens.first
    }

    /// Waits for `name` to come to the front and, when more actions follow (keystrokes that need a window), for
    /// it to have a focused window. Returns the failure message; nil when ready or when nothing follows.
    private func waitReady(_ name: String, moreActionsFollow: Bool) async -> String? {
        let arrived = await waitForFront(name)
        guard moreActionsFollow else { return nil }
        guard arrived else { return "app did not come to front" }
        let deadline = waitNow().advanced(by: windowTimeout)
        while !ax.frontmostHasWindow() {
            if waitNow() >= deadline { return "no window in \(name)" }
            await waitSleep(.milliseconds(50))
        }
        return nil
    }

    func waitForFront(_ name: String) async -> Bool {
        let want = name.lowercased()
        func isFront() -> Bool {
            guard let f = ax.frontmostAppName()?.lowercased(), !f.isEmpty else { return false }
            return f == want || f.contains(want) || want.contains(f)
        }
        let deadline = waitNow().advanced(by: frontTimeout)
        while !isFront() {
            if waitNow() >= deadline { return false }
            await waitSleep(.milliseconds(50))
        }
        return true
    }

    /// Rejects points outside every screen (skipped when no screens are known).
    private func checkOnScreen(_ r: TargetResolution, checked: Bool) -> TargetResolution {
        guard checked, case .point(let p) = r else { return r }
        let screens = ax.screenRectsCG()
        if screens.isEmpty || screens.contains(where: { $0.contains(p) }) { return r }
        return .failure("point off screen")
    }

    /// One walk; if it just exposed a Chromium page tree, wait for the tree to build and walk once more.
    /// A flag left by a walk nobody re-walked for (the harness paths) is cleared first, so it costs no wait here.
    /// The caller checks for cancellation after this returns: a cancelled wait returns the thin first walk.
    /// The walk returned is kept for spoken lookups when `KeptRead.stamp` allows (NH-204); a cancelled one is not.
    func freshElements() async -> [UIElementInfo] {
        keptRead = nil
        let screens = ax.screenRectsCG()
        let stamp = watcher.flatMap { KeptRead.stamp($0.log(), frontmost: $0.frontmostPID(), nowMs: $0.nowMs()) }
        _ = ax.didJustExpose()
        let first = ax.actionableElements()
        guard ax.didJustExpose() else { keep(first, stamp: stamp, screens: screens); return first }
        try? await Task.sleep(for: exposureSettle)
        if Task.isCancelled { return first }
        let second = ax.actionableElements()
        keep(second, stamp: stamp, screens: screens)
        return second
    }

    /// "find <words>": the focused window is walked, offscreen parts included, for the words; the match is scrolled
    /// into view and kept for `takeFound()`. With `movePointer` (the spoken command) the pointer is left on it, so a
    /// bare "click" follows; the model's find never moves it. Nothing natively and a harness: agent-desktop's find and
    /// scroll-to. A cancel (a spoken stop) is seen after the walk and again before the scroll.
    private func findOnPage(_ words: String, movePointer: Bool) async throws -> String? {
        found = nil
        guard words.count <= PageFind.maxWords else { return "text too long" }
        guard !PageFind.normalize(words).isEmpty else { return "nothing to find" }
        PipelineLog.info("find: walking the page (len=\(words.count))")
        _ = ax.didJustExpose()
        var match = ax.findOnPage(words: words)
        if ax.didJustExpose() {
            try? await Task.sleep(for: exposureSettle)
            if !Task.isCancelled { match = ax.findOnPage(words: words) }
        }
        if Task.isCancelled { return Self.cancelled }
        if let match {
            guard let frame = await ax.scrollIntoView(match) else {
                return Task.isCancelled ? Self.cancelled : "couldn't scroll to \(words)"
            }
            if Task.isCancelled { return Self.cancelled }
            var shown = match
            shown.frame = frame
            found = shown
            if movePointer { try await input.glide(to: shown.clickPoint(screens: ax.screenRectsCG()), durationMs: pointerGlideMs) }
            return nil
        }
        if let harness, let m = await harness.find(app: ax.frontmostAppName(), surface: nil, name: words) {
            if Task.isCancelled { return Self.cancelled }
            switch await act(harness, .scrollTo(ref: m.ref)) {
            case .delivered: break
            case .failed(let message), .notDelivered(let message): return message
            case .elementChanged: return Self.elementChanged
            }
            found = UIElementInfo(id: 0, frame: .zero, title: m.name, role: m.role, ref: m.ref)
            return nil
        }
        return Task.isCancelled ? Self.cancelled : PageFind.failure(words)
    }

    /// "read_page": the focused window's visible text as one `page:` reading for the next step. A cancel (a spoken
    /// stop) is seen after the walk, before anything is kept. Always the native walk: an agent-desktop snapshot holds
    /// no static text.
    private func readPage() async -> String? {
        // Room for the label, so the cut mark is never trimmed off the end.
        switch await pageTextRead(limit: PageText.limit - PageText.readingLabel.count - 2) {
        case .failure(let f): return f.line
        case .success(let text): addPageReading(text); return nil
        }
    }

    /// The focused window's visible text, joined and cut to `limit` by `PageText`; `read_page` and `browser.page_text`
    /// both read it here.
    func pageTextRead(limit: Int) async -> Result<String, ActionFailure> {
        _ = ax.didJustExpose()
        var runs = ax.pageText()
        if ax.didJustExpose() {
            try? await Task.sleep(for: exposureSettle)
            if !Task.isCancelled { runs = ax.pageText() }
        }
        if Task.isCancelled { return .failure(ActionFailure(Self.cancelled)) }
        let text = PageText.join(runs, limit: limit)
        guard !text.isEmpty else { return .failure(ActionFailure(Self.noPageText)) }
        PipelineLog.info("read_page: \(text.count) characters", detail: text)
        return .success(text)
    }

    /// The element behind a resolved click point, the walker that handed it out, and the elements it was chosen among:
    /// a step's label (the task loop's walker, or this executor's while badges are up), an overlay number or a named
    /// element (this executor's walker). Grid
    /// cells, points, the cursor and agent-desktop elements have none.
    func clickedElement(_ t: ClickTarget, at p: CGPoint, named: [UIElementInfo]?,
                                screens: [CGRect]) -> (UIElementInfo, any ElementProviding, [UIElementInfo])? {
        let pool: [UIElementInfo]
        let walker: any ElementProviding
        switch t {
        case .label:
            // With badges up the task loop takes them as the step's labels: their ids are this executor's walk.
            if case .labels = overlay.state { walker = ax } else if let labelWalker { walker = labelWalker } else { return nil }
            pool = Array((labelSnapshot ?? [:]).values)
        case .numbered:
            guard case .labels(let shown) = overlay.state else { return nil }
            pool = Array(shown.values); walker = ax
        case .element:
            pool = named ?? []; walker = ax
        case .cursor, .point: return nil
        }
        guard let element = pool.first(where: { $0.ref == nil && $0.clickPoint(screens: screens) == p }) else { return nil }
        return (element, walker, pool)
    }

    private func namedElements(for target: ClickTarget) async -> [UIElementInfo]? {
        if case .element = target { return await freshElements() }
        return nil
    }

    private func namedElements(for target: MoveTarget) async -> [UIElementInfo]? {
        if case .element = target { return await freshElements() }
        return nil
    }

    private func resolveClick(_ t: ClickTarget, elements: [UIElementInfo]?) -> TargetResolution {
        var needsElements = false, direct = false
        if case .element = t { needsElements = true }
        if case .point = t { direct = true }
        let cursor = input.currentMouseLocation()
        if case .cursor = t, cursor == nil { return .failure(Self.pointerUnknown) }
        return checkOnScreen(TargetResolver.resolveClick(t, overlay: overlay.state, cursor: cursor ?? .zero,
                                           elements: elements ?? (needsElements ? ax.actionableElements() : []),
                                           screens: ax.screenRectsCG(), labels: labelSnapshot), checked: direct)
    }

    func resolveMove(_ t: MoveTarget, elements: [UIElementInfo]? = nil) -> TargetResolution {
        var needsElements = false, direct = false
        if case .element = t { needsElements = true }
        switch t { case .point, .relative: direct = true; default: break }
        let cursor = input.currentMouseLocation()
        if case .relative = t, cursor == nil { return .failure(Self.pointerUnknown) }
        return checkOnScreen(TargetResolver.resolveMove(t, overlay: overlay.state, cursor: cursor ?? .zero,
                                          elements: elements ?? (needsElements ? ax.actionableElements() : []),
                                          screens: ax.screenRectsCG(), labels: labelSnapshot), checked: direct)
    }

    /// A spoken stop: releases a mouse button a command left held (`hold click`), leaving any grid or labels shown.
    /// Does nothing during a native drag: the drag releases its own button when it ends or fails.
    public func releaseHeldButton() {
        guard !dragInFlight else { return }
        keptRead = nil
        input.releaseAll()
        pressed = []
    }

    /// Safety net for pause/quit: release any held mouse button and drop any grid/labels overlay.
    public func releaseAll() {
        keptRead = nil
        input.releaseAll()
        pressed = []
        overlay.hide()
    }
}

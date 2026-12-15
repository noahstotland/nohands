import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import NoHandsCore

/// A walk that also says how it went (`AXQuery` conforms); `ScreenObserver` uses it to report a cut list.
public protocol WalkReporting: Sendable {
    func walk(screens: [CGRect]) -> (elements: [UIElementInfo], report: WalkReport)
}

/// Queries the frontmost app's accessibility tree.
/// Closed menu items are intentionally not collected (menu bar items are): "click edit" then
/// "click copy" works once the menu is open.
/// Threading contract: all mutable state (`elements`) is guarded by `lock`; every method may be called
/// from any thread. Returned ids are only valid until the next `actionableElements()` call.
public final class AXQuery: WalkReporting, @unchecked Sendable {
    private let lock = NSLock()
    private var elements: [Int: AXUIElement] = [:]
    private var exposedPids: Set<pid_t> = []
    /// Whether each app bundle (by path) builds its web tree only when asked; read from disk once. Guarded by `lock`.
    private var webContentBundles: [String: Bool] = [:]
    /// Set when a pid is first exposed; cleared by `didJustExpose()`.
    private var justExposed = false
    /// Browser windows and tabs handed to the task loop as opaque ids, matched by `CFEqual` so one element keeps one
    /// id for the whole task. Cleared by `resetBrowserTokens()`; guarded by `lock`.
    private var browserTokens: [(token: String, element: AXUIElement)] = []
    /// The element the last `findOnPage` matched, under the id it handed out; `scrollIntoView` acts on it. Guarded by `lock`.
    private var foundElement: (id: Int, element: AXUIElement)?
    private var nextFoundID = 1_000_000

    static let maxDepth = 30   // YouTube links sit ~23 levels below the window
    public static let defaultMaxNodes = 2000
    public static let defaultBudget: Duration = .milliseconds(150)
    private let maxNodes: Int
    private let budget: Duration
    static let chromiumBundleIDs = WalkPolicy.knownChromiumBrowsers

    /// The defaults keep voice commands snappy; the task loop's observations can afford a larger walk
    /// (web pages hold ~1000 nodes behind a busy browser toolbar).
    public init(budget: Duration = AXQuery.defaultBudget, maxNodes: Int = AXQuery.defaultMaxNodes) {
        self.budget = budget
        self.maxNodes = maxNodes
    }

    /// Whether `app` builds its web accessibility tree only when asked: a known Chromium browser, or any app with
    /// Electron or Chromium in its `Contents/Frameworks` folder (`WalkPolicy.exposesWebContent`), read once per bundle.
    func exposesWebContent(_ app: NSRunningApplication) -> Bool {
        if let id = app.bundleIdentifier, Self.chromiumBundleIDs.contains(id) { return true }
        guard let bundle = app.bundleURL?.path else { return false }
        if let known = lock.withLock({ webContentBundles[bundle] }) { return known }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bundle + "/Contents/Frameworks")) ?? []
        let exposes = WalkPolicy.exposesWebContent(bundleID: app.bundleIdentifier, frameworks: names)
        lock.withLock { webContentBundles[bundle] = exposes }
        return exposes
    }

    /// Chromium and Electron build the page's accessibility tree lazily; flag it once per pid. Returns whether the app
    /// is one (exposed now or earlier).
    /// The page tree appears ~0.5 s AFTER exposure and this never waits, so the first walk of a freshly exposed
    /// app is thin. Callers that need page content check `didJustExpose()` and re-observe (the task loop
    /// settles then); the voice path accepts a thin first walk. `AXEnhancedUserInterface` is never set: both honour
    /// `AXManualAccessibility`, and the other breaks window moves and animations.
    @discardableResult
    func exposeWebContent(_ app: NSRunningApplication, _ appEl: AXUIElement) -> Bool {
        guard exposesWebContent(app) else { return false }
        let pid = app.processIdentifier
        let first = lock.withLock {
            let inserted = exposedPids.insert(pid).inserted
            if inserted { justExposed = true }
            return inserted
        }
        // Chrome answers with an error code but does start building the tree.
        if first { AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        return true
    }

    /// True once after a walk first exposed a Chromium or Electron app (see `exposeWebContent`); reading clears it.
    public func didJustExpose() -> Bool {
        lock.withLock {
            defer { justExposed = false }
            return justExposed
        }
    }

    private func focusedWindow() -> (app: NSRunningApplication, appEl: AXUIElement, window: AXUIElement)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.05)
        guard let w = Self.element(appEl, kAXFocusedWindowAttribute) else { return nil }
        return (app, appEl, w)
    }

    public func focusedWindowTitle() -> String? {
        guard let f = focusedWindow() else { return nil }
        return Self.string(f.window, kAXTitleAttribute)
    }

    /// URL of the first web area in the focused window, else the window's AXDocument.
    public func webURL() -> String? {
        guard let f = focusedWindow() else { return nil }
        exposeWebContent(f.app, f.appEl)
        var visited = 0
        let deadline = ContinuousClock.now.advanced(by: budget)
        func find(_ el: AXUIElement, depth: Int) -> String? {
            guard depth <= Self.maxDepth, visited < maxNodes, ContinuousClock.now < deadline else { return nil }
            visited += 1
            AXUIElementSetMessagingTimeout(el, 0.05)
            if Self.string(el, kAXRoleAttribute) == "AXWebArea" {
                return Self.urlString(Self.attr(el, "AXURL"))
            }
            for c in Self.elements(el, kAXChildrenAttribute) {
                if let u = find(c, depth: depth + 1) { return u }
            }
            return nil
        }
        if let u = find(f.window, depth: 1) { return u }
        return Self.urlString(Self.attr(f.window, "AXDocument"))
    }

    static func urlString(_ v: CFTypeRef?) -> String? {
        guard let v else { return nil }
        if CFGetTypeID(v) == CFURLGetTypeID() { return (v as! URL).absoluteString }
        if let s = v as? String, !s.isEmpty { return s }
        return nil
    }

    /// Whether the focused window is in full screen; nil when there is no window or it does not say.
    public func focusedWindowIsFullScreen() -> Bool? {
        focusedWindow().flatMap { Self.attr($0.window, "AXFullScreen") as? Bool }
    }

    /// Whether the focused element takes typed text (a text field, text area, search field or combo box), so a
    /// player's letter key would be typed into it.
    public func focusedElementIsTextInput() -> Bool {
        guard let f = focusedWindow() else { return false }
        exposeWebContent(f.app, f.appEl)
        // Chromium may not have built the page tree yet: an unreadable focus there could be the search box.
        guard let element = Self.element(f.appEl, kAXFocusedUIElementAttribute) else {
            return exposesWebContent(f.app)
        }
        AXUIElementSetMessagingTimeout(element, 0.05)
        return ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(Self.string(element, kAXRoleAttribute))
            || Self.string(element, kAXSubroleAttribute) == "AXSearchField"
    }

    /// Roles whose title never names a control to press: climbing stops here.
    private static let containerRoles: Set<String> = ["AXWindow", "AXApplication", "AXSheet", "AXWebArea", "AXDrawer", "AXScrollArea"]

    private static let pressRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton"]

    /// Hit-tests the app that owns the window under `point` (`HitOwner`, from the window server's list), and the
    /// frontmost app when that hit test fails (the menu bar belongs to the window server). Never the system-wide
    /// element: a timeout set there changes the default for every element.
    public func elementTitle(at point: CGPoint) -> String? {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let owner = HitOwner.pid(at: point, windows: Self.onScreenWindows(), own: getpid(), frontmost: front)
        for pid in owner == front ? [front] : [owner, front] {
            if let hit = Self.title(at: point, inApp: pid) { return hit }
        }
        return nil
    }

    /// On-screen windows front to back, as the window server lists them (owner and bounds need no permission).
    static func onScreenWindows() -> [WindowEntry] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
            return WindowEntry(pid: pid, bounds: bounds, alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// The press title at `point` in app `pid`: nil when the hit test failed, `.some(nil)` when it hit nothing titled.
    private static func title(at point: CGPoint, inApp pid: pid_t) -> String?? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, readTimeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appEl, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return nil }
        // The first title seen is kept as a fallback; a button, link or menu item above it names the press better
        // (an icon or label inside "Send" must not hide it).
        var first: String?
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(element, 0.05)
            let role = string(element, kAXRoleAttribute) ?? ""
            if containerRoles.contains(role) { break }
            let title = string(element, kAXTitleAttribute) ?? string(element, kAXDescriptionAttribute)
                ?? (role == "AXStaticText" ? string(element, kAXValueAttribute) : nil)
            if let title {
                if pressRoles.contains(role) { return .some(title) }
                first = first ?? title
            }
            guard let parent = self.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        return .some(first)
    }

    public func focusedElementTitle() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.05)
        guard let element = Self.element(appEl, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.05)
        guard ["AXButton", "AXPopUpButton", "AXMenuButton", "AXLink"].contains(Self.string(element, kAXRoleAttribute)) else { return nil }
        return Self.string(element, kAXTitleAttribute) ?? Self.string(element, kAXDescriptionAttribute)
    }

    public func frontmostAppName() -> String? {
        NSWorkspace.shared.frontmostApplication?.localizedName
    }

    static let otherBrowserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "com.operasoftware.Opera", "org.chromium.Chromium", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "com.kagi.kagimacOS", "app.zen-browser.zen",
    ]

    public func frontmostIsBrowser() -> Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return Self.chromiumBundleIDs.contains(id) || Self.otherBrowserBundleIDs.contains(id)
    }

    /// A search box gets its own, larger walk: a page's field sits deep in the tree, behind the browser's
    /// toolbar, and the command is worth most of a second.
    static let searchBudget: Duration = .milliseconds(800)
    static let searchMaxNodes = 4000

    /// The page's search box (inside the first web area) when there is one, else the window's (a native
    /// search field, or a text field named "search"). Menus and the address bar are never candidates.
    public func searchFieldFrame() -> CGRect? {
        guard let f = focusedWindow() else { return nil }
        exposeWebContent(f.app, f.appEl)
        let screens = Self.screenRectsCG()
        var visited = 0
        let deadline = ContinuousClock.now.advanced(by: Self.searchBudget)
        func names(_ el: AXUIElement) -> [String] {
            [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXIdentifierAttribute]
                .compactMap { Self.string(el, $0) }
        }
        func find(_ el: AXUIElement, depth: Int, skippingWebAreas: Bool) -> CGRect? {
            guard depth <= Self.maxDepth, visited < Self.searchMaxNodes, ContinuousClock.now < deadline else { return nil }
            visited += 1
            AXUIElementSetMessagingTimeout(el, 0.05)
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if role == "AXMenuBar" || role == "AXMenuItem" || role == "AXMenu" { return nil }
            if skippingWebAreas && role == "AXWebArea" { return nil }
            if SearchField.roles.contains(role) {
                let subrole = Self.string(el, kAXSubroleAttribute)
                if SearchField.matches(role: role, subrole: subrole, names: names(el)),
                   let frame = Self.frame(el), frame.width > 0, frame.height > 0, screens.contains(where: { $0.intersects(frame) }) {
                    return frame
                }
            }
            for c in Self.elements(el, kAXChildrenAttribute) {
                if let hit = find(c, depth: depth + 1, skippingWebAreas: skippingWebAreas) { return hit }
            }
            return nil
        }
        // The page first: a browser's own toolbar also has text fields ("Address and search bar").
        if let web = Self.firstWebArea(f.window, depth: 1, visited: &visited, limit: Self.searchMaxNodes, deadline: deadline) {
            if let hit = find(web, depth: 1, skippingWebAreas: false) { return hit }
            visited = 0
        }
        return find(f.window, depth: 1, skippingWebAreas: true)
    }

    // MARK: find on page

    /// A find walks the whole page, so it gets more nodes than a search does, and the same time.
    static let findBudget: Duration = .milliseconds(800)
    static let findMaxNodes = 6000
    /// How long `scrollIntoView` re-reads the frame of an element the page was asked to scroll.
    static let scrollSettle: Duration = .milliseconds(300)
    /// Roles whose own value is what the user reads. No other role offers its value: a field holds the user's data.
    static let valueTextRoles: Set<String> = ["AXStaticText", "AXHeading"]
    /// `kAXScrollToVisibleAction`, which Swift does not import.
    static let scrollToVisibleAction = "AXScrollToVisible"
    static let findContainerRoles: Set<String> = ["AXLink", "AXButton"]
    static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSecureTextField", "AXComboBox", "AXSearchField"]

    /// Walks the focused window for an element whose title, description (or, for static text and headings, value)
    /// matches `words`, offscreen ones included: the page's web area first, then the rest of the window, menus never.
    /// A text inside a link or button (within three levels) reports that link or button. Stops on an exact match,
    /// when the budget runs out, or when the calling task is cancelled. The match is remembered for `scrollIntoView`.
    public func findOnPage(words: String) -> UIElementInfo? {
        lock.withLock { foundElement = nil }
        var matcher = PageFind.Matcher(words: words)
        guard let f = focusedWindow() else { return nil }
        exposeWebContent(f.app, f.appEl)
        var visited = 0
        var nextID = 0
        var bestElement: AXUIElement?
        let deadline = ContinuousClock.now.advanced(by: Self.findBudget)

        /// A frame the walk can use: finite and not empty.
        func usableFrame(_ el: AXUIElement) -> CGRect? {
            guard let r = Self.frame(el), r.origin.x.isFinite, r.origin.y.isFinite, r.width.isFinite, r.height.isFinite,
                  r.width > 0, r.height > 0 else { return nil }
            return r
        }
        func title(_ el: AXUIElement) -> String? {
            Self.string(el, kAXTitleAttribute) ?? Self.string(el, kAXDescriptionAttribute)
        }
        /// Offers one text; true when the walk can stop (an exact match).
        func offer(_ text: String, role: String, reporting el: AXUIElement, enclosing: (el: AXUIElement, role: String, depth: Int)?,
                   depth: Int) -> Bool {
            guard matcher.wouldTake(text), let own = usableFrame(el) else { return false }
            var target = el, frame = own, name = text, targetRole = role
            if Self.valueTextRoles.contains(role), let c = enclosing, depth - c.depth <= 3, let cf = usableFrame(c.el) {
                (target, frame, name, targetRole) = (c.el, cf, title(c.el) ?? text, c.role)
            }
            nextID += 1
            let info = UIElementInfo(id: nextID, frame: frame, title: name, role: targetRole)
            let exact = matcher.offer(text, element: info)
            if matcher.best?.id == info.id { bestElement = target }
            return exact
        }
        func visit(_ el: AXUIElement, depth: Int, skippingWebAreas: Bool,
                   enclosing: (el: AXUIElement, role: String, depth: Int)?) -> Bool {
            guard depth <= Self.maxDepth, visited < Self.findMaxNodes, ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            visited += 1
            AXUIElementSetMessagingTimeout(el, 0.05)
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if role == "AXMenuBar" || role == "AXMenuItem" || role == "AXMenu" { return false }
            if skippingWebAreas && role == "AXWebArea" { return false }
            var texts: [String] = []
            let secure = role == "AXSecureTextField" || (role == "AXTextField" && Self.string(el, kAXSubroleAttribute) == "AXSecureTextField")
            if !secure {
                texts = [Self.string(el, kAXTitleAttribute), Self.string(el, kAXDescriptionAttribute)].compactMap { $0 }
                if Self.valueTextRoles.contains(role), let v = Self.string(el, kAXValueAttribute) { texts.append(v) }
            }
            for t in texts where offer(t, role: role, reporting: el, enclosing: enclosing, depth: depth) { return true }
            // A text-entry element's children hold what the user typed (a contenteditable editor's draft is static
            // text under an AXTextArea): never walk into one.
            if Self.textEntryRoles.contains(role) || secure { return false }
            let inner = Self.findContainerRoles.contains(role) ? (el, role, depth) : enclosing
            for c in Self.elements(el, kAXChildrenAttribute) {
                if visit(c, depth: depth + 1, skippingWebAreas: skippingWebAreas, enclosing: inner) { return true }
            }
            return false
        }
        // The page first: a browser's own toolbar holds titles too.
        if let web = Self.firstWebArea(f.window, depth: 1, visited: &visited, limit: Self.findMaxNodes, deadline: deadline) {
            // A match on the page wins over one in the browser's own chrome (a tab title, a bookmark).
            if visit(web, depth: 1, skippingWebAreas: false, enclosing: nil) || matcher.best != nil {
                return finishFind(matcher, bestElement)
            }
            visited = 0
        }
        _ = visit(f.window, depth: 1, skippingWebAreas: true, enclosing: nil)
        return finishFind(matcher, bestElement)
    }

    private func finishFind(_ matcher: PageFind.Matcher, _ element: AXUIElement?) -> UIElementInfo? {
        guard !Task.isCancelled, let best = matcher.best, let element else { return nil }
        let id = lock.withLock { () -> Int in
            nextFoundID += 1
            foundElement = (nextFoundID, element)
            return nextFoundID
        }
        var info = best
        info.id = id
        return info
    }

    /// Asks the page to scroll the element `findOnPage` returned into view, then re-reads its frame for up to 300 ms
    /// until it is on a screen (and in the focused window). Nil when the element is not the last find's, the action
    /// fails, or the frame never comes on screen.
    public func scrollIntoView(_ element: UIElementInfo) async -> CGRect? {
        guard let el = lock.withLock({ foundElement.flatMap { $0.id == element.id ? $0.element : nil } }),
              AXUIElementPerformAction(el, Self.scrollToVisibleAction as CFString) == .success else { return nil }
        let deadline = ContinuousClock.now.advanced(by: Self.scrollSettle)
        while !Task.isCancelled {
            let screens = Self.screenRectsCG()
            let window = focusedWindowFrame()
            if let r = Self.frame(el), r.width > 0, r.height > 0, screens.contains(where: { $0.intersects(r) }),
               window.map({ $0.intersects(r) }) ?? true { return r }
            if ContinuousClock.now >= deadline { return nil }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    // MARK: read page

    /// Reading a page's text is bounded like a search: it stops at the screen, so it needs less than a find.
    static let pageTextBudget: Duration = .milliseconds(500)
    static let pageTextMaxNodes = 4000
    /// A text run keeps this many characters (an element's usual title is cut at 120).
    static let pageTextRunLimit = 400
    /// Roles whose own value is page text. A link or button offers its title instead.
    static let pageTextRoles: Set<String> = ["AXStaticText", "AXHeading"]

    /// The visible text of the focused window in reading order (the walk's depth-first order): `AXStaticText` and
    /// `AXHeading` values, `AXLink` and `AXButton` titles, only for elements on a screen. In a browser only the first
    /// web area; elsewhere the whole window, menus never. Fields and secure fields are never read, nor walked into
    /// (a contenteditable editor's draft is static text under a text area). Stops at the budget, the node limit, or
    /// when the calling task is cancelled.
    public func pageText() -> [String] {
        guard let f = focusedWindow() else { return [] }
        exposeWebContent(f.app, f.appEl)
        let screens = Self.screenRectsCG()
        let deadline = ContinuousClock.now.advanced(by: Self.pageTextBudget)
        var visited = 0
        var runs: [String] = []
        func onScreen(_ el: AXUIElement) -> Bool {
            guard let r = Self.frame(el), r.origin.x.isFinite, r.origin.y.isFinite, r.width.isFinite, r.height.isFinite,
                  r.width > 0, r.height > 0 else { return false }
            return screens.contains { $0.intersects(r) }
        }
        func visit(_ el: AXUIElement, depth: Int) {
            guard depth <= Self.maxDepth, visited < Self.pageTextMaxNodes, ContinuousClock.now < deadline,
                  !Task.isCancelled else { return }
            visited += 1
            AXUIElementSetMessagingTimeout(el, 0.05)
            let role = Self.string(el, kAXRoleAttribute) ?? ""
            if role == "AXMenuBar" || role == "AXMenuItem" || role == "AXMenu" { return }
            if Self.textEntryRoles.contains(role) || Self.string(el, kAXSubroleAttribute) == "AXSecureTextField" { return }
            if Self.pageTextRoles.contains(role) {
                if let t = Self.string(el, kAXValueAttribute, limit: Self.pageTextRunLimit)
                    ?? Self.string(el, kAXTitleAttribute, limit: Self.pageTextRunLimit), onScreen(el) { runs.append(t) }
            } else if Self.findContainerRoles.contains(role) {
                if let t = Self.string(el, kAXTitleAttribute, limit: Self.pageTextRunLimit)
                    ?? Self.string(el, kAXDescriptionAttribute, limit: Self.pageTextRunLimit), onScreen(el) { runs.append(t) }
            }
            for c in Self.elements(el, kAXChildrenAttribute) { visit(c, depth: depth + 1) }
        }
        var seen = 0
        let root = Self.firstWebArea(f.window, depth: 1, visited: &seen, limit: Self.pageTextMaxNodes, deadline: deadline)
        visit(root ?? f.window, depth: 1)
        return runs
    }

    /// The id for a browser window or tab element (`prefix` "w" or "t"): the same element always gets the same id.
    func browserToken(for el: AXUIElement, prefix: String) -> String {
        lock.withLock {
            if let known = browserTokens.first(where: { CFEqual($0.element, el) }) { return known.token }
            let token = "\(prefix)\(browserTokens.count + 1)"
            browserTokens.append((token, el))
            return token
        }
    }

    func browserElement(forToken token: String) -> AXUIElement? {
        lock.withLock { browserTokens.first { $0.token == token }?.element }
    }

    public func resetBrowserTokens() { lock.withLock { browserTokens = [] } }

    /// The first `AXWebArea` under `el` (depth-first), within the node limit and deadline; one call per node visited.
    static func firstWebArea(_ el: AXUIElement, depth: Int, visited: inout Int, limit: Int,
                             deadline: ContinuousClock.Instant) -> AXUIElement? {
        guard depth <= maxDepth, visited < limit, ContinuousClock.now < deadline else { return nil }
        visited += 1
        let v = batch(el, [kAXRoleAttribute, kAXChildrenAttribute])
        if str(v[0]) == "AXWebArea" { return el }
        for c in axElements(v[1]) {
            if let w = firstWebArea(c, depth: depth + 1, visited: &visited, limit: limit, deadline: deadline) { return w }
        }
        return nil
    }

    public func element(for id: Int) -> AXUIElement? {
        lock.withLock { elements[id] }
    }

    public func actionableElements() -> [UIElementInfo] { actionableElements(screens: Self.screenRectsCG()) }

    /// `screens` (CG rects, see `screenRectsCG()`) is read by the caller on the main actor, so this walk can run
    /// on any thread without touching NSScreen.
    public func actionableElements(screens: [CGRect]) -> [UIElementInfo] { walk(screens: screens).elements }

    /// The frontmost app's actionable elements and how the walk went. Menu bar first (cheap, always present), then,
    /// in a browser or Electron app, the focused window's page, then every window, then the app's other children
    /// (an open menu). Each element carries its surface, states and value, and its frame clipped to what shows.
    public func walk(screens: [CGRect]) -> (elements: [UIElementInfo], report: WalkReport) {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            lock.withLock { elements = [:] }
            return ([], WalkReport())
        }
        var phases: [WalkPhase] = []
        var mark = ContinuousClock.now
        var marked = 0
        func phase(_ name: String, _ nodes: Int) {
            let now = ContinuousClock.now
            phases.append(WalkPhase(name: name, ms: Int(mark.duration(to: now) / .milliseconds(1)), nodes: nodes - marked))
            (mark, marked) = (now, nodes)
        }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, Self.readTimeout)
        let exposedBefore = lock.withLock { exposedPids.contains(app.processIdentifier) }
        let web = exposeWebContent(app, appEl)   // may block briefly; must precede the walk deadline
        phase("expose", 0)
        let policy = WalkPolicy.pick(isBrowser: frontmostIsBrowser() || web,
                                     default: WalkPolicy(budget: budget, maxNodes: maxNodes, pageFirst: false))
        let deadline = ContinuousClock.now.advanced(by: policy.budget)
        var walker = Walker(screens: screens, maxNodes: policy.maxNodes, deadline: deadline)
        let v = Self.batch(appEl, [kAXMenuBarAttribute, kAXFocusedWindowAttribute, kAXWindowsAttribute, kAXChildrenAttribute])
        walker.calls += 1 + (web && !exposedBefore ? 1 : 0)   // the app batch, and `AXManualAccessibility` when first set
        let focused = Self.axElement(v[1])
        var focusedFrame: CGRect?
        if let focused {
            let f = Self.batch(focused, [kAXPositionAttribute, kAXSizeAttribute])
            walker.calls += 1
            focusedFrame = Self.frame(position: f[0], size: f[1])
        }
        walker.cover = focusedFrame.map { [$0] } ?? []

        if let bar = Self.axElement(v[0]) {
            walker.visit(bar, Walker.Context(surface: .focusedWindow, stopAtMenuBarItems: true))
        }
        phase("menu bar", walker.visited)
        if policy.pageFirst, let focused {
            var seen = 0
            if let page = Self.firstWebArea(focused, depth: 1, visited: &seen, limit: policy.maxNodes, deadline: deadline) {
                walker.visit(page, Walker.Context(clip: focusedFrame, surface: .focusedWindow))
            }
            walker.calls += seen
        }
        phase("page", walker.visited)
        // The app lists its windows front to back: only one after the focused window can be behind it.
        var afterFocused = false
        for w in Self.axElements(v[2]) {
            walker.lastText = nil
            let front = focused.map { CFEqual($0, w) } ?? false
            walker.visit(w, Walker.Context(surface: front ? .focusedWindow : .otherWindow, behindFocused: afterFocused))
            if front { afterFocused = true }
        }
        for c in Self.axElements(v[3]) {
            walker.lastText = nil
            walker.visit(c, Walker.Context(surface: .otherWindow))
        }
        phase("windows", walker.visited)

        var infos: [UIElementInfo] = []
        var map: [Int: AXUIElement] = [:]
        for (i, found) in walker.found.enumerated() {
            infos.append(UIElementInfo(id: i, frame: found.frame, title: found.title, role: found.role, value: found.value,
                                       states: found.states, near: found.near, surface: found.surface))
            map[i] = found.element
        }
        lock.withLock { elements = map }
        let report = WalkReport(nodes: walker.visited, calls: walker.calls, found: infos.count, complete: !walker.cut, phases: phases)
        return (infos, report)
    }

    // MARK: activation

    public func activate(appNamed name: String) -> Bool {
        guard let match = lookupApp(named: name) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let app = match.running {
            if app.isHidden { app.unhide() }
            if let url = app.bundleURL {
                // openApplication works where a plain activate() can be refused (cooperative activation).
                NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
                return true
            }
            return app.activate()
        }
        guard let url = match.bundleURL else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
        return true
    }

    /// Opens `url` in the named app (nil when no such app) or in the default handler. Returns the handler's name.
    public func open(url: URL, appNamed: String?) -> String? {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if let appNamed {
            guard let match = lookupApp(named: appNamed), let bundle = match.running?.bundleURL ?? match.bundleURL else { return nil }
            if let app = match.running, app.isHidden { app.unhide() }
            NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: config) { _, _ in }
            return match.running?.localizedName ?? Self.displayName(of: bundle)
        }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            NSWorkspace.shared.open(url)
            return ""
        }
        NSWorkspace.shared.open([url], withApplicationAt: handler, configuration: config) { _, _ in }
        return Self.displayName(of: handler)
    }

    public func frontmostHasWindow() -> Bool { focusedWindow() != nil }

    // MARK: window geometry

    /// AX reports window frames in CG (top-left origin) coordinates already.
    public func focusedWindowFrame() -> CGRect? {
        guard let f = focusedWindow() else { return nil }
        return Self.frame(f.window)
    }

    /// Position first (so a window that would overflow its current screen can still shrink), then size, then
    /// position again: apps clamp the size to their minimum and some only honour the origin once the size fits.
    public func setFocusedWindowFrame(_ frame: CGRect) -> Bool {
        guard let f = focusedWindow() else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(f.window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        var origin = frame.origin, size = frame.size
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return false }
        AXUIElementSetMessagingTimeout(f.window, 0.5)
        let moved = AXUIElementSetAttributeValue(f.window, kAXPositionAttribute as CFString, p)
        let sized = AXUIElementSetAttributeValue(f.window, kAXSizeAttribute as CFString, s)
        _ = AXUIElementSetAttributeValue(f.window, kAXPositionAttribute as CFString, p)
        return moved == .success || sized == .success
    }

    static func displayName(of bundle: URL) -> String {
        let info = Bundle(url: bundle)?.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String)
            ?? bundle.deletingPathExtension().lastPathComponent
    }

    private struct AppMatch { var running: NSRunningApplication?; var bundleURL: URL? }

    /// Running apps first (exact, prefix, contains on the localized name), then installed ones (exact, prefix).
    private func lookupApp(named name: String) -> AppMatch? {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let runningCands = running.enumerated().compactMap { (i, app) in app.localizedName.map { (name: $0, id: i) } }
        if let i = AppNameMatcher.best(for: q, in: runningCands) {
            return AppMatch(running: running[i], bundleURL: running[i].bundleURL)
        }

        var installed: [(url: URL, names: [String])] = []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for dir in ["/Applications", "/System/Applications", "/Applications/Utilities",
                    "/System/Applications/Utilities", home + "/Applications"] {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "app" {
                var names = [url.deletingPathExtension().lastPathComponent]
                if let info = Bundle(url: url)?.infoDictionary {
                    for k in ["CFBundleDisplayName", "CFBundleName"] {
                        if let s = info[k] as? String { names.append(s) }
                    }
                }
                installed.append((url, names))
            }
        }
        let flat = installed.flatMap { e in e.names.map { (name: $0, id: e.url) } }
        guard let url = AppNameMatcher.best(for: q, in: flat, allowContains: false) else { return nil }
        return AppMatch(running: nil, bundleURL: url)
    }

    // MARK: screens

    /// Screen frames in CG (top-left origin) coordinates, flipped using the PRIMARY screen height.
    public static func screenRectsCG() -> [CGRect] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        let h = primary.frame.height
        // The flip is its own inverse; toAppKit(rect) performs it.
        return screens.map { CoordinateMapper.toAppKit($0.frame, primaryScreenHeight: h) }
    }

    /// Screen areas minus menu bar and Dock, CG coordinates, in `NSScreen.screens` order like `screenRectsCG()`.
    public static func visibleScreenRectsCG() -> [CGRect] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        let h = primary.frame.height
        return screens.map { CoordinateMapper.toAppKit($0.visibleFrame, primaryScreenHeight: h) }
    }

    // MARK: attribute helpers

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    /// The messaging timeout every element the helpers return gets, so no element NoHands calls waits on the
    /// 6 s default. A press sets `pressTimeout` on its element first.
    static let readTimeout: Float = 0.05
    static let pressTimeout: Float = 0.5

    static func element(_ el: AXUIElement, _ name: String, timeout: Float = readTimeout) -> AXUIElement? {
        axElement(attr(el, name), timeout: timeout)
    }

    static func elements(_ el: AXUIElement, _ name: String, timeout: Float = readTimeout) -> [AXUIElement] {
        axElements(attr(el, name), timeout: timeout)
    }

    static func string(_ el: AXUIElement, _ name: String, limit: Int = 120) -> String? {
        str(attr(el, name), limit: limit)
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        let v = batch(el, [kAXPositionAttribute, kAXSizeAttribute])
        return frame(position: v[0], size: v[1])
    }

    /// Several attributes in one `AXUIElementCopyMultipleAttributeValues` call, in `names` order; a slot the element
    /// does not support (an error value or null) is nil, and every slot is nil when the call fails.
    static func batch(_ el: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out) == .success,
              let values = out as? [CFTypeRef], values.count == names.count else { return Array(repeating: nil, count: names.count) }
        return values.map { v in
            if CFGetTypeID(v) == CFNullGetTypeID() { return nil }
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v
        }
    }

    static func axElement(_ v: CFTypeRef?, timeout: Float = readTimeout) -> AXUIElement? {
        guard let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let el = v as! AXUIElement
        AXUIElementSetMessagingTimeout(el, timeout)
        return el
    }

    static func axElements(_ v: CFTypeRef?, timeout: Float = readTimeout) -> [AXUIElement] {
        let list = (v as? [AXUIElement]) ?? []
        for el in list { AXUIElementSetMessagingTimeout(el, timeout) }
        return list
    }

    static func str(_ v: CFTypeRef?, limit: Int = 120) -> String? {
        guard let s = v as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(limit))
    }

    static func bool(_ v: CFTypeRef?) -> Bool? { (v as? NSNumber)?.boolValue }

    static func rawValue(_ v: CFTypeRef?) -> RawValue? {
        if let s = str(v) { return .text(s) }
        if let v, CFGetTypeID(v) == CFNumberGetTypeID() || CFGetTypeID(v) == CFBooleanGetTypeID(), let n = v as? NSNumber {
            return .number(n.doubleValue)
        }
        return nil
    }

    static func frame(position p: CFTypeRef?, size s: CFTypeRef?) -> CGRect? {
        guard let p, CFGetTypeID(p) == AXValueGetTypeID(), let s, CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    struct Found {
        var element: AXUIElement; var frame: CGRect; var title: String; var role: String; var near: String? = nil
        var value: String? = nil; var states: [String] = []; var surface: ElementSurface = .focusedWindow
    }

    struct Walker {
        /// Read from every node in one call.
        static let nodeAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXEnabledAttribute,
                                     kAXFocusedAttribute, kAXSelectedAttribute]
        /// Read from a listed element in a second call; the value only where `ElementRules.readsValue` allows.
        static let detailAttributes = [kAXHelpAttribute, "AXPlaceholderValue", "AXExpanded"]

        /// What a node inherits from the walk above it.
        struct Context {
            var depth = 1
            /// The visible area: its window, scroll areas and web area intersected; nil for no clip (the menu bar).
            var clip: CGRect? = nil
            var surface: ElementSurface
            var stopAtMenuBarItems = false
            var inField = false
            var insidePressable = false
            /// Inside a web area: an overlay there (an ARIA menu) narrows the page's clip instead of replacing it.
            var inWeb = false
            /// A window listed after the focused one: its elements wholly inside the focused window are hidden.
            var behindFocused = false
        }

        let screens: [CGRect]
        let maxNodes: Int
        let deadline: ContinuousClock.Instant
        var found: [Found] = []
        var visited = 0
        /// Accessibility calls made, for `WalkReport`.
        var calls = 0
        /// Set when the budget stopped the walk before it finished.
        var cut = false
        /// Frames in front of other windows (the focused window): an other window's element wholly behind one is dropped.
        var cover: [CGRect] = []
        var seen: [CFHashCode: [AXUIElement]] = [:]
        /// The latest visible static text or heading passed in this window, so an untitled control or a generic link
        /// or button can say what it sits next to (`PageText.near`).
        var lastText: String?
        /// Visible texts passed, in walk order: an untitled press-only element (a clickable group) is named after the
        /// first text inside it.
        var texts: [String] = []

        init(screens: [CGRect], maxNodes: Int, deadline: ContinuousClock.Instant) {
            self.screens = screens
            self.maxNodes = maxNodes
            self.deadline = deadline
        }

        var exhausted: Bool { visited >= maxNodes || ContinuousClock.now >= deadline }

        mutating func firstVisit(_ el: AXUIElement) -> Bool {
            let h = CFHash(el)
            if seen[h]?.contains(where: { CFEqual($0, el) }) == true { return false }
            seen[h, default: []].append(el)
            return true
        }

        /// The visible part of `frame` under `clip`, on a screen.
        func visible(_ frame: CGRect?, _ clip: CGRect?) -> CGRect? {
            guard let frame, let r = VisibleArea.clip(frame, to: clip), VisibleArea.onScreen(r, screens: screens) else { return nil }
            return r
        }

        mutating func visit(_ el: AXUIElement, _ context: Context) {
            guard context.depth <= AXQuery.maxDepth, firstVisit(el) else { return }
            if exhausted { cut = true; return }
            visited += 1
            calls += 1
            var ctx = context
            let v = AXQuery.batch(el, Self.nodeAttributes)
            let role = AXQuery.str(v[0]) ?? ""
            let subrole = AXQuery.str(v[1])
            let frame = AXQuery.frame(position: v[4], size: v[5])
            switch role {
            case "AXSheet", "AXPopover", "AXMenu":
                // Drawn over the window (a native menu or popover can reach past it): its own frame is the clip. On a
                // page it stays inside the page; with no usable frame the inherited clip stands.
                ctx.surface = .overlay
                if let frame, VisibleArea.usable(frame) { ctx.clip = ctx.inWeb ? VisibleArea.narrow(ctx.clip, by: frame) : frame }
            case "AXWindow":
                ctx.clip = VisibleArea.narrow(ctx.clip, by: frame)
                ctx.behindFocused = VisibleArea.mayBeCovered(listedAfterFocused: ctx.behindFocused, subrole: subrole)
            case "AXScrollArea", "AXWebArea":
                ctx.clip = VisibleArea.narrow(ctx.clip, by: frame)
                if role == "AXWebArea" { ctx.inWeb = true }
            default: break
            }
            let probes = ElementRules.probesPress(role: role, insidePressable: ctx.insidePressable)
            let candidate = ElementRules.actionableRoles.contains(role) || probes
            let shown = candidate || (!ctx.inField && AXQuery.pageTextRoles.contains(role)) ? visible(frame, ctx.clip) : nil
            var pressable = false
            if probes, shown != nil {
                calls += 1
                var names: CFArray?
                pressable = AXUIElementCopyActionNames(el, &names) == .success
                    && ((names as? [String]) ?? []).contains(kAXPressAction as String)
            }
            var listed: Int?
            if let shown, ElementRules.isActionable(role: role, pressable: pressable, insidePressable: ctx.insidePressable) {
                if !ctx.behindFocused || !VisibleArea.covered(shown, by: cover) {
                    add(el, role: role, subrole: subrole, frame: shown, node: v, surface: ctx.surface)
                    listed = found.count - 1
                }
                ctx.insidePressable = true
            } else if shown != nil, AXQuery.pageTextRoles.contains(role) {
                calls += 1
                if let t = AXQuery.string(el, kAXValueAttribute, limit: AXQuery.pageTextRunLimit) ?? AXQuery.str(v[2], limit: AXQuery.pageTextRunLimit) {
                    lastText = t
                    texts.append(t)
                }
            }
            // Menu bar items open menus whose contents are not on screen; do not descend into them.
            if ctx.stopAtMenuBarItems && role == "AXMenuBarItem" { return }
            if role == "AXMenuItem" { return }
            // A container wholly outside its clip shows nothing inside it.
            if ctx.clip == .zero { return }
            // Under a field its children are the user's own text (a contenteditable draft): never a `near:` source.
            ctx.inField = ctx.inField || AXQuery.textEntryRoles.contains(role)
            ctx.depth += 1
            let mark = texts.count
            for c in AXQuery.axElements(v[6]) {
                if exhausted { cut = true; break }
                visit(c, ctx)
            }
            if let listed, found[listed].title.isEmpty, ElementRules.namedByContent(role: role), texts.count > mark {
                found[listed].title = String(texts[mark].prefix(120))
            }
        }

        /// Reads the element's details (one more call) and lists it with its name, value, states and hint.
        private mutating func add(_ el: AXUIElement, role: String, subrole: String?, frame: CGRect, node v: [CFTypeRef?],
                                  surface: ElementSurface) {
            let value = ElementRules.readsValue(role: role, subrole: subrole)
            calls += 1
            let d = AXQuery.batch(el, Self.detailAttributes + (value ? [kAXValueAttribute] : []))
            let raw = RawElement(role: role, subrole: subrole, title: AXQuery.str(v[2]), description: AXQuery.str(v[3]),
                                 help: AXQuery.str(d[0]), placeholder: AXQuery.str(d[1]), value: value ? AXQuery.rawValue(d[3]) : nil,
                                 enabled: AXQuery.bool(v[7]), focused: AXQuery.bool(v[8]), selected: AXQuery.bool(v[9]),
                                 expanded: AXQuery.bool(d[2]))
            let shown = ElementRules.describe(raw)
            // An untitled control, or a generic link or button ("Read more"), says what it sits next to.
            let near = ElementRules.wantsNear(role: role, title: shown.title) ? lastText.flatMap(PageText.near) : nil
            found.append(Found(element: el, frame: frame, title: shown.title, role: role, near: near, value: shown.value,
                               states: shown.states, surface: surface))
        }
    }
}

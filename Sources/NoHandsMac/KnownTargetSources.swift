import Foundation
import AppKit
import CoreGraphics
import os
import NoHandsCore

/// The names behind the known-target close (NH-218), gathered off the audio path and read by the merge window off the
/// main actor when a pause comes. Nothing here walks the screen when asked:
/// - elements: the executor's kept read (NH-204), served only while `KeptRead.mayServe` holds at that moment;
/// - apps: running apps (kept current from launch and quit notices) plus one scan of the installed apps; none until the
///   scan is done, so a running-only list never closes "open safari" while Safari Technology Preview is installed;
/// - menus and tabs: the front app's menu item names (every level, as the `menu` command searches them) and the front
///   browser window's tab titles, read after a menu or tab command ran in that app, kept until it quits. The executor
///   reads again when it acts. A list that has gone stale (an item added since) can still close a name that a new item
///   now extends; the executor then picks the item it would have picked for those words.
final class KnownTargetSources: Sendable {
    private struct Kept: Sendable {
        var titles: [String]
        var stamp: KeptStamp
        var screens: [CGRect]
    }
    private struct State: Sendable {
        var kept: Kept?
        /// The screens now, set on the main actor (at start and when the displays change): the kept read serves only
        /// for the screens it was walked for.
        var screens: [CGRect]
        var running: [String] = []
        var installed: [String]?
        var menus: [Int32: [String]] = [:]
        var tabs: [Int32: [String]] = [:]
    }
    private let state: OSAllocatedUnfairLock<State>
    private let watcher: (any ScreenWatching)?
    private let hardware: (any HardwareInputReading)?

    init(watcher: (any ScreenWatching)?, hardware: (any HardwareInputReading)?, screens: [CGRect]) {
        self.state = OSAllocatedUnfairLock(initialState: State(screens: screens))
        self.watcher = watcher
        self.hardware = hardware
    }

    private func frontmostPID() -> Int32? { watcher?.frontmostPID() }

    /// The names at hand now.
    func current() -> KnownTargets {
        let s = state.withLock { $0 }
        var elements: [String]?
        if let k = s.kept, let watcher,
           KeptRead.mayServe(k.stamp, log: watcher.log(), frontmost: watcher.frontmostPID(), nowMs: watcher.nowMs(),
                             sameScreens: k.screens == s.screens, inputAgoMs: ActionExecutor.inputAgoMs(hardware)) {
            elements = k.titles
        }
        let pid = frontmostPID()
        return KnownTargets(elements: elements, apps: s.installed.map { $0 + s.running },
                            menus: pid.flatMap { s.menus[$0] }, tabs: pid.flatMap { s.tabs[$0] })
    }

    /// The executor's kept read changed; nil dropped it.
    func kept(_ read: KeptLookup?) {
        let kept = read.map { Kept(titles: $0.elements.map(\.title), stamp: $0.stamp, screens: $0.screens) }
        state.withLock { $0.kept = kept }
    }

    func setScreens(_ screens: [CGRect]) { state.withLock { $0.screens = screens } }
    func setRunning(_ names: [String]) { state.withLock { $0.running = names } }
    func setInstalled(_ names: [String]) { state.withLock { $0.installed = names } }
    /// The app names at hand as read (running, then installed), for acoustic scoring (NH-219).
    func appNames() -> [String] { state.withLock { $0.running + ($0.installed ?? []) } }
    func setTabs(_ titles: [String], pid: Int32) { state.withLock { $0.tabs[pid] = titles } }
    func appQuit(pid: Int32) { state.withLock { $0.menus[pid] = nil; $0.tabs[pid] = nil } }

    /// After `actions` ran: a spoken menu command reads the front app's menu names again, a tab command the front
    /// browser window's tab titles, in the background.
    func refresh(after actions: [Action], ax: any ElementProviding) {
        let menu = actions.contains { if case .menuItem(_, exact: false) = $0 { true } else { false } }
        let tab = actions.contains {
            switch $0 {
            case .goToTab, .listTabs, .selectTab, .closeTab, .closeOtherTabs: true
            default: false
            }
        }
        guard menu || tab, let pid = frontmostPID() else { return }
        Task.detached { [self] in
            if menu {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, AXMenuReader.readTimeout)
                let entries = AXQuery.element(app, kAXMenuBarAttribute, timeout: AXMenuReader.readTimeout)
                    .flatMap { Self.menuEntries(menuBar: AXMenuElement(element: $0)) }
                // A read cut short or failed is no list: a name it missed could be longer than the one spoken.
                state.withLock { $0.menus[pid] = entries.map(KnownTargets.menuNames) }
            }
            if tab, let read = ax.browserWindows(), let window = read.windows.first(where: \.front) ?? read.windows.first,
               frontmostPID() == pid {
                setTabs(window.tabs.map(\.title), pid: pid)
            }
        }
    }

    /// Every item of every menu below the bar, breadth first as `AXMenuReader` walks, the Apple menu left out; nil when
    /// a read failed (a timeout, a busy app) or the time or item budget cut the walk short.
    static func menuEntries<Node: MenuReadable>(menuBar: Node, budget: Duration = .seconds(2),
                                                now: () -> ContinuousClock.Instant = { .now }) -> [MenuEntry]? {
        let deadline = now().advanced(by: budget)
        guard let tops = menuBar.children() else { return nil }
        var queue: [(menu: Node, path: [String])] = []
        for top in tops.dropFirst() {
            guard let title = top.title(), let menus = top.children() else { return nil }
            if !title.isEmpty { queue += menus.map { ($0, [title]) } }
        }
        var out: [MenuEntry] = []
        var next = 0
        while next < queue.count {
            let (menu, path) = queue[next]
            next += 1
            guard let items = menu.children() else { return nil }
            for item in items {
                guard out.count < AXMenuReader.maxItems, now() < deadline, let title = item.title() else { return nil }
                if title.isEmpty { continue }   // a separator
                guard let subs = item.children() else { return nil }
                out.append(MenuEntry(title: title, path: path, enabled: true, hasSubmenu: !subs.isEmpty))
                queue += subs.map { ($0, path + [title]) }
            }
        }
        return out
    }

    /// The names of the regular apps running now.
    @MainActor static func runningAppNames() -> [String] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
    }

    /// The installed apps' names in the folders `open <app>` searches (`AXQuery.lookupApp`): file name, display name
    /// and bundle name.
    static func installedAppNames() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var names: [String] = []
        for dir in ["/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities",
                    home + "/Applications"] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "app" {
                names.append(url.deletingPathExtension().lastPathComponent)
                let info = Bundle(url: url)?.infoDictionary
                for key in ["CFBundleDisplayName", "CFBundleName"] { if let s = info?[key] as? String { names.append(s) } }
            }
        }
        return names
    }
}

/// One element of a menu bar tree for the known-menu walk, telling a failed read apart from an empty one.
protocol MenuReadable {
    /// The title, "" for a separator; nil when the read failed.
    func title() -> String?
    /// The children, [] for none; nil when the read failed.
    func children() -> [Self]?
}

private struct AXMenuElement: MenuReadable {
    let element: AXUIElement

    func title() -> String? {
        read(kAXTitleAttribute).map { String((($0 as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
    }

    func children() -> [AXMenuElement]? {
        read(kAXChildrenAttribute).map { value in
            ((value as? [AXUIElement]) ?? []).map { AXUIElementSetMessagingTimeout($0, AXMenuReader.readTimeout); return AXMenuElement(element: $0) }
        }
    }

    /// The attribute's value (an empty string when the element has none); nil when the read failed.
    private func read(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value ?? "" as CFString
        case .noValue, .attributeUnsupported: return "" as CFString
        default: return nil
        }
    }
}

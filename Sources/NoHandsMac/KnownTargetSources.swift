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
                AXUIElementSetMessagingTimeout(app, 0.25)
                let entries = AXQuery.element(app, kAXMenuBarAttribute).flatMap { Self.menuEntries(menuBar: AXMenuNode($0)) }
                // A read cut short is no list: a name it missed could be longer than the one spoken.
                state.withLock { $0.menus[pid] = entries.map(KnownTargets.menuNames) }
            }
            if tab, let read = ax.browserWindows(), let window = read.windows.first(where: \.front) ?? read.windows.first,
               frontmostPID() == pid {
                setTabs(window.tabs.map(\.title), pid: pid)
            }
        }
    }

    /// Every item of every menu below the bar, breadth first as `AXMenuReader` walks, the Apple menu left out; nil when
    /// the time or item budget cut the walk short.
    static func menuEntries(menuBar: some MenuNode, budget: Duration = .seconds(2),
                            now: () -> ContinuousClock.Instant = { .now }) -> [MenuEntry]? {
        let deadline = now().advanced(by: budget)
        var queue: [(menu: any MenuNode, path: [String])] = []
        for top in menuBar.children.dropFirst() {
            guard let title = top.title else { continue }
            queue += top.children.map { ($0, [title]) }
        }
        var out: [MenuEntry] = []
        var next = 0
        while next < queue.count {
            let (menu, path) = queue[next]
            next += 1
            for item in menu.children {
                guard out.count < AXMenuReader.maxItems, now() < deadline else { return nil }
                guard let title = item.title else { continue }   // a separator
                let subs = item.children
                out.append(MenuEntry(title: title, path: path, enabled: item.enabled, hasSubmenu: !subs.isEmpty))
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

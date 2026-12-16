import Foundation
import AppKit
import NoHandsCore
import NoHandsMac

// `thread-dump [--app Messages|Mail|Slack] [--out <file>] [--count N]` (plan C1): waits 3 s, walks the conversation
// window of the frontmost app (or the named one) as the thread reader does, writes the tree to a fixture file (mode
// 600), and prints the turns the app's parser reads from it. `thread-dump --from <file>` parses a dumped file again.
// The file holds the thread's text: it stays on this Mac; strip or replace private text before it goes in the repo.

@MainActor func threadDump(_ args: [String]) -> Int32 {
    var rest = args
    var appName: String?, out: String?, from: String?, count: Int?
    while let flag = rest.first {
        rest.removeFirst()
        guard let value = rest.first else { usage() }
        rest.removeFirst()
        switch flag {
        case "--app": appName = value
        case "--out": out = value
        case "--from": from = value
        case "--count": guard let n = Int(value) else { usage() }; count = n
        default: usage()
        }
    }
    let limits = ThreadLimits(count: count ?? ThreadLimits.maxCount)
    let snapshot: ThreadSnapshot
    let app: ThreadApp
    if let from {
        do { snapshot = try JSONDecoder().decode(ThreadSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath: from))) } catch {
            fail("thread-dump: can't read \(from): \(sanitized(error.localizedDescription))")
        }
        guard let a = ThreadApp(rawValue: appName ?? snapshot.app) else { fail("thread-dump: unknown app \(sanitized(snapshot.app))") }
        app = a
    } else {
        guard Permissions.accessibilityGranted(prompt: false) else { fail("thread-dump: allow this terminal in Accessibility first") }
        print("switch to the conversation; reading in 3 s")
        Thread.sleep(forTimeInterval: 3)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard let a = appName.flatMap(ThreadApp.init(rawValue:)) ?? ThreadApp(bundleID: front) else {
            fail("thread-dump: the front app is not Messages, Mail or Slack (or pass --app)")
        }
        app = a
        let walker = AXThreadWalker()
        if let why = walker.withheld(app) { fail("thread-dump: \(why)") }
        guard let snap = walker.snapshot(app) else { fail("thread-dump: \(app.rawValue) has no window") }
        snapshot = snap
        let path = out ?? "thread-\(app.rawValue.lowercased()).json"
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try ConfigFile.writePrivateFile(try enc.encode(snap), at: URL(fileURLWithPath: path)) } catch {
            fail("thread-dump: can't write \(path): \(sanitized(error.localizedDescription))")
        }
        print("wrote \(snap.elements.count) elements to \(path) (private: it holds the thread's text)")
    }
    let read = ThreadReader.read(snapshot, parser: app.parser, limits: limits)
    print("\(app.rawValue): title \(read.title ?? "(unknown)"), \(read.turns.count) turns, \(read.dropped) older left out")
    for t in read.turns { print("  [\(t.speaker)\(t.time.map { " @ " + $0 } ?? "")] \(t.text)") }
    return 0
}

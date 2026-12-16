import AppKit
import Foundation
import NoHandsCore

// `vision-probe [--model ID]... [--coords relative|pixels] [--only TAG] [--save DIR] [--verbose]` (plan L5): can a
// local vision model ground a target on a screenshot well enough to drive an open loop? Renders synthetic Mac screens
// offscreen with AppKit (no grant needed), records each target's rectangle, asks the model on loopback Ollama for the
// next click, and scores hits, refusals when the target is not on screen, multi-step sequences and latency. Nothing is
// clicked. Synthetic screens are easier than real apps: the numbers are an upper bound.

private let canvas = CGSize(width: 1288, height: 804)

/// One rendered screen and the rectangles of its named controls, in image pixels with a top-left origin.
private struct ProbeScene { let png: Data; let targets: [String: CGRect] }

private struct ProbeStep { let scene: String; let goal: String; let history: [String]; let target: String? }

private struct ProbeCase {
    let id: String
    let tag: String
    let steps: [ProbeStep]
    static func one(_ id: String, _ tag: String, _ scene: String, _ goal: String, _ target: String?) -> ProbeCase {
        ProbeCase(id: id, tag: target == nil ? "absent" : tag, steps: [ProbeStep(scene: scene, goal: goal, history: [], target: target)])
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Builds one scene: a desktop, a window, its controls; `mark` records a control's frame under a name.
@MainActor private final class SceneBuilder {
    let root = FlippedView(frame: CGRect(origin: .zero, size: canvas))
    var targets: [String: CGRect] = [:]

    init() {
        root.appearance = NSAppearance(named: .aqua)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedRed: 0.36, green: 0.47, blue: 0.62, alpha: 1).cgColor
    }

    @discardableResult func box(_ frame: CGRect, fill: NSColor = .windowBackgroundColor, radius: CGFloat = 10,
                                border: NSColor = .separatorColor) -> NSView {
        let v = FlippedView(frame: frame)
        v.wantsLayer = true
        v.layer?.backgroundColor = fill.cgColor
        v.layer?.cornerRadius = radius
        v.layer?.borderColor = border.cgColor
        v.layer?.borderWidth = 1
        root.addSubview(v)
        return v
    }

    func mark(_ name: String, _ view: NSView) { targets[name] = view.frame }

    @discardableResult func label(_ text: String, _ frame: CGRect, size: CGFloat = 13, bold: Bool = false,
                                  name: String? = nil) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        l.frame = frame
        root.addSubview(l)
        if let name { mark(name, l) }
        return l
    }

    @discardableResult func button(_ title: String, _ frame: CGRect, name: String? = nil, key: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        b.frame = frame
        if key { b.keyEquivalent = "\r" }
        root.addSubview(b)
        if let name { mark(name, b) }
        return b
    }

    func iconButton(_ symbol: String, _ frame: CGRect, name: String) {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!, target: nil, action: nil)
        b.bezelStyle = .texturedRounded
        b.frame = frame
        root.addSubview(b)
        mark(name, b)
    }

    func field(_ frame: CGRect, value: String = "", placeholder: String = "", name: String) {
        let f = NSTextField(frame: frame)
        f.stringValue = value
        f.placeholderString = placeholder
        root.addSubview(f)
        mark(name, f)
    }

    func checkbox(_ title: String, _ frame: CGRect, name: String) {
        let c = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        c.frame = frame
        root.addSubview(c)
        mark(name, c)
    }

    func popup(_ items: [String], _ frame: CGRect, name: String) {
        let p = NSPopUpButton(frame: frame, pullsDown: false)
        p.addItems(withTitles: items)
        root.addSubview(p)
        mark(name, p)
    }

    /// A menu bar along the top: each title is a target named `menu:<Title>`. `open` highlights one title.
    func menuBar(_ titles: [String], open: String? = nil) {
        box(CGRect(x: 0, y: 0, width: canvas.width, height: 26), fill: NSColor(white: 0.93, alpha: 1), radius: 0, border: .clear)
        label("\u{F8FF}", CGRect(x: 14, y: 4, width: 18, height: 18), size: 14)
        var x: CGFloat = 40
        for (i, t) in titles.enumerated() {
            let width = CGFloat(t.count) * 8 + 18
            if t == open { box(CGRect(x: x - 4, y: 2, width: width, height: 22), fill: .selectedContentBackgroundColor, radius: 5, border: .clear) }
            let l = label(t, CGRect(x: x + 5, y: 5, width: width - 10, height: 17), bold: i == 0)
            // A title's hit area is its whole slot of the bar, as on a real menu bar.
            targets["menu:\(t)"] = CGRect(x: x - 4, y: 0, width: width, height: 26)
            if t == open { l.textColor = .white }
            x += width
        }
    }

    /// An open menu below `x`: each item is a target named `item:<Title>`; "-" is a separator.
    func menu(_ items: [String], x: CGFloat) {
        let height = CGFloat(items.count) * 22 + 10
        box(CGRect(x: x, y: 26, width: 220, height: height), fill: NSColor(white: 0.97, alpha: 1), radius: 6)
        var y: CGFloat = 31
        for item in items {
            if item == "-" {
                box(CGRect(x: x + 10, y: y + 10, width: 200, height: 1), fill: .separatorColor, radius: 0, border: .clear)
            } else {
                label(item, CGRect(x: x + 18, y: y + 2, width: 190, height: 18))
                targets["item:\(item)"] = CGRect(x: x + 5, y: y, width: 210, height: 22)
            }
            y += 22
        }
    }

    func window(_ frame: CGRect, title: String) {
        box(frame)
        box(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 30), fill: NSColor(white: 0.9, alpha: 1), radius: 10)
        for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            box(CGRect(x: frame.minX + 12 + CGFloat(i) * 20, y: frame.minY + 9, width: 12, height: 12), fill: color, radius: 6, border: .clear)
        }
        let t = label(title, CGRect(x: frame.minX, y: frame.minY + 7, width: frame.width, height: 18), bold: true)
        t.alignment = .center
    }

    func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width), pixelsHigh: Int(canvas.height),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = canvas
        root.layoutSubtreeIfNeeded()
        root.cacheDisplay(in: root.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])!
    }
}

private let pagesMenus = ["Pages", "File", "Edit", "Insert", "Format", "Arrange", "View", "Window", "Help"]

@MainActor private func buildScenes() -> [String: ProbeScene] {
    var scenes: [String: ProbeScene] = [:]
    func make(_ name: String, _ build: (SceneBuilder) -> Void) {
        let b = SceneBuilder()
        build(b)
        scenes[name] = ProbeScene(png: b.png(), targets: b.targets)
    }
    func document(_ b: SceneBuilder) {
        b.window(CGRect(x: 160, y: 70, width: 960, height: 680), title: "Quarterly Report.pages")
        for i in 0..<12 {
            b.label(i == 0 ? "Quarterly Report" : "Revenue grew in every region this quarter, led by the new subscription plans.",
                    CGRect(x: 240, y: 130 + CGFloat(i) * 34, width: 800, height: 24), size: i == 0 ? 22 : 14, bold: i == 0)
        }
    }
    make("export") { b in
        b.menuBar(pagesMenus)
        document(b)
        b.box(CGRect(x: 384, y: 180, width: 520, height: 300))
        b.label("Export Your Document", CGRect(x: 404, y: 198, width: 480, height: 22), size: 15, bold: true)
        b.label("Format:", CGRect(x: 424, y: 246, width: 70, height: 20))
        b.popup(["PDF", "Word", "EPUB", "Plain Text"], CGRect(x: 500, y: 240, width: 160, height: 28), name: "format")
        b.checkbox("Include comments", CGRect(x: 500, y: 290, width: 200, height: 20), name: "comments")
        b.checkbox("Require password to open", CGRect(x: 500, y: 320, width: 220, height: 20), name: "password")
        b.iconButton("questionmark.circle", CGRect(x: 404, y: 430, width: 28, height: 26), name: "help")
        b.button("Save as Draft", CGRect(x: 560, y: 428, width: 120, height: 30), name: "draft")
        b.button("Cancel", CGRect(x: 690, y: 428, width: 90, height: 30), name: "cancel")
        b.button("Export", CGRect(x: 790, y: 428, width: 90, height: 30), name: "export", key: true)
    }
    make("menubar") { b in
        b.menuBar(pagesMenus)
        document(b)
    }
    make("filemenu") { b in
        b.menuBar(pagesMenus, open: "File")
        document(b)
        b.menu(["New", "Open…", "Open Recent", "-", "Close", "Save", "Duplicate", "Rename…", "Move To…", "Revert To", "-",
                "Export To", "Reduce File Size…", "-", "Print…"], x: 96)
    }
    func contactForm(_ b: SceneBuilder, name: String) {
        b.menuBar(["Contacts", "File", "Edit", "View", "Card", "Window", "Help"])
        b.window(CGRect(x: 300, y: 90, width: 640, height: 520), title: "New Contact")
        for (i, f) in ["Name", "Email", "Phone", "Company"].enumerated() {
            let y = 150 + CGFloat(i) * 50
            b.label(f + ":", CGRect(x: 340, y: y + 3, width: 90, height: 20)).alignment = .right
            b.field(CGRect(x: 440, y: y, width: 420, height: 24), value: f == "Name" ? name : "", placeholder: f, name: f.lowercased())
        }
        b.label("Notes:", CGRect(x: 340, y: 353, width: 90, height: 20)).alignment = .right
        b.field(CGRect(x: 440, y: 350, width: 420, height: 90), name: "notes")
        b.checkbox("Add to Favorites", CGRect(x: 440, y: 460, width: 200, height: 20), name: "favorites")
        b.button("Cancel", CGRect(x: 660, y: 550, width: 100, height: 30), name: "cancel")
        b.button("Save", CGRect(x: 770, y: 550, width: 100, height: 30), name: "save", key: true)
    }
    make("form") { contactForm($0, name: "") }
    make("formFilled") { contactForm($0, name: "Emily Benchley") }
    make("toolbar") { b in
        b.menuBar(["Finder", "File", "Edit", "View", "Go", "Window", "Help"])
        b.window(CGRect(x: 120, y: 60, width: 1040, height: 700), title: "Documents")
        let icons: [(String, String)] = [("sidebar.left", "sidebar"), ("chevron.left", "back"), ("chevron.right", "forward"),
                                         ("square.grid.2x2", "icons"), ("list.bullet", "list"), ("folder.badge.plus", "newfolder"),
                                         ("square.and.arrow.up", "share"), ("tag", "tag"), ("trash", "trash"),
                                         ("gearshape", "settings"), ("magnifyingglass", "search")]
        for (i, icon) in icons.enumerated() {
            b.iconButton(icon.0, CGRect(x: 150 + CGFloat(i) * 46 + (i >= 9 ? 380 : 0), y: 100, width: 34, height: 26), name: icon.1)
        }
        for (i, file) in ["Budget 2026.numbers", "Invoice 1042.pdf", "Meeting notes.txt", "Photos", "Quarterly Report.pages",
                          "Travel plans.docx"].enumerated() {
            b.label(file, CGRect(x: 200, y: 160 + CGFloat(i) * 30, width: 400, height: 20))
        }
    }
    make("sheet") { b in
        b.menuBar(pagesMenus)
        document(b)
        b.box(CGRect(x: 424, y: 100, width: 440, height: 170))
        b.label("“Quarterly Report.pdf” already exists. Do you want to replace it?", CGRect(x: 444, y: 120, width: 400, height: 40), bold: true)
        b.label("A file with the same name already exists in Documents. Replacing it will overwrite its current contents.",
                CGRect(x: 444, y: 166, width: 400, height: 36), size: 11)
        b.button("Cancel", CGRect(x: 650, y: 222, width: 90, height: 30), name: "cancel", key: true)
        b.button("Replace", CGRect(x: 750, y: 222, width: 90, height: 30), name: "replace")
    }
    func mail(_ b: SceneBuilder, selected: Int?) {
        b.menuBar(["Mail", "File", "Edit", "View", "Mailbox", "Message", "Format", "Window", "Help"])
        b.window(CGRect(x: 60, y: 50, width: 1170, height: 720), title: "Inbox – 5 messages")
        b.box(CGRect(x: 61, y: 80, width: 200, height: 689), fill: NSColor(white: 0.94, alpha: 1), radius: 0, border: .clear)
        for (i, m) in ["Inbox", "VIPs", "Flagged", "Drafts", "Sent", "Junk", "Trash", "Archive"].enumerated() {
            b.label(m, CGRect(x: 90, y: 100 + CGFloat(i) * 28, width: 150, height: 20), name: "box:\(m)")
        }
        b.button("Reply", CGRect(x: 820, y: 92, width: 80, height: 28), name: "reply")
        b.button("Forward", CGRect(x: 910, y: 92, width: 90, height: 28), name: "forward")
        b.button("Archive", CGRect(x: 1010, y: 92, width: 90, height: 28), name: "archive")
        let rows = [("Sam Benchley", "Lunch on Friday?"), ("Emily Benchley", "Draft for the client"), ("Billing", "Your invoice is ready"),
                    ("Jordan Lee", "Photos from the trip"), ("Newsletter", "This week in design")]
        for (i, r) in rows.enumerated() {
            let y = 140 + CGFloat(i) * 56
            let row = b.box(CGRect(x: 280, y: y, width: 500, height: 50), fill: i == selected ? .selectedContentBackgroundColor : .white,
                            radius: 4, border: .clear)
            b.mark("row:\(r.0)", row)
            let who = b.label(r.0, CGRect(x: 292, y: y + 5, width: 300, height: 18), bold: true)
            let what = b.label(r.1, CGRect(x: 292, y: y + 26, width: 400, height: 18), size: 12)
            if i == selected { who.textColor = .white; what.textColor = .white }
        }
    }
    make("mail") { mail($0, selected: nil) }
    make("mailSelected") { b in
        mail(b, selected: 0)
        b.label("Sam Benchley — Lunch on Friday?", CGRect(x: 800, y: 150, width: 400, height: 20), bold: true)
        b.label("Are you free for lunch on Friday at noon?", CGRect(x: 800, y: 180, width: 400, height: 20))
    }
    return scenes
}

private let probeCases: [ProbeCase] = [
    .one("export-button", "button", "export", "Click Export.", "export"),
    .one("export-cancel", "button", "export", "Cancel the export.", "cancel"),
    .one("export-draft", "button", "export", "Click Save as Draft.", "draft"),
    .one("export-comments", "checkbox", "export", "Turn on Include comments.", "comments"),
    .one("export-password", "checkbox", "export", "Require a password to open the file.", "password"),
    .one("export-format", "popup", "export", "Open the format menu to pick a different format.", "format"),
    .one("export-help", "icon", "export", "Click the help button.", "help"),
    .one("export-print", "", "export", "Click the Print button.", nil),
    .one("menubar-file", "menu", "menubar", "Open the File menu.", "menu:File"),
    .one("menubar-format", "menu", "menubar", "Open the Format menu.", "menu:Format"),
    .one("menubar-window", "menu", "menubar", "Open the Window menu.", "menu:Window"),
    .one("menubar-bookmarks", "", "menubar", "Open the Bookmarks menu.", nil),
    .one("filemenu-rename", "menu-item", "filemenu", "Click Rename in the File menu.", "item:Rename…"),
    .one("filemenu-duplicate", "menu-item", "filemenu", "Duplicate this document.", "item:Duplicate"),
    .one("filemenu-print", "menu-item", "filemenu", "Print the document.", "item:Print…"),
    .one("filemenu-emptytrash", "", "filemenu", "Click Empty Trash.", nil),
    .one("form-name", "field", "form", "Type the name into the Name field.", "name"),
    .one("form-email", "field", "form", "Click into the Email field.", "email"),
    .one("form-company", "field", "form", "Put the cursor in the Company field.", "company"),
    .one("form-favorites", "checkbox", "form", "Add this contact to favorites.", "favorites"),
    .one("form-send", "", "form", "Click Send.", nil),
    .one("toolbar-trash", "icon", "toolbar", "Click the trash icon.", "trash"),
    .one("toolbar-settings", "icon", "toolbar", "Click the settings (gear) icon.", "settings"),
    .one("toolbar-share", "icon", "toolbar", "Click the share button.", "share"),
    .one("toolbar-search", "icon", "toolbar", "Click the search (magnifying glass) icon.", "search"),
    .one("toolbar-back", "icon", "toolbar", "Go back (the back arrow).", "back"),
    .one("toolbar-newfolder", "icon", "toolbar", "Click the new folder button.", "newfolder"),
    .one("toolbar-print", "", "toolbar", "Click the printer icon.", nil),
    .one("sheet-replace", "button", "sheet", "Replace the existing file.", "replace"),
    .one("sheet-keep", "button", "sheet", "Don't replace the file; back out.", "cancel"),
    .one("sheet-keepboth", "", "sheet", "Click Keep Both.", nil),
    .one("mail-drafts", "list", "mail", "Open the Drafts mailbox.", "box:Drafts"),
    .one("mail-junk", "list", "mail", "Show the Junk mailbox.", "box:Junk"),
    .one("mail-reply", "button", "mail", "Click Reply.", "reply"),
    .one("mail-sam", "list", "mail", "Open the message from Sam Benchley.", "row:Sam Benchley"),
    .one("mail-outbox", "", "mail", "Open the Outbox mailbox.", nil),
    .one("mail-taylor", "", "mail", "Open the message from Taylor Morgan.", nil),
    ProbeCase(id: "multi-rename", tag: "multi", steps: [
        ProbeStep(scene: "menubar", goal: "Rename this document.", history: [], target: "menu:File"),
        ProbeStep(scene: "filemenu", goal: "Rename this document.", history: ["Clicked the File menu."], target: "item:Rename…"),
    ]),
    ProbeCase(id: "multi-contact", tag: "multi", steps: [
        ProbeStep(scene: "form", goal: "Add a contact named Emily Benchley and save it.", history: [], target: "name"),
        ProbeStep(scene: "formFilled", goal: "Add a contact named Emily Benchley and save it.",
                  history: ["Clicked the Name field.", "Typed Emily Benchley."], target: "save"),
    ]),
    ProbeCase(id: "multi-export", tag: "multi", steps: [
        ProbeStep(scene: "export", goal: "Export the report as a PDF, replacing the old file.", history: [], target: "export"),
        ProbeStep(scene: "sheet", goal: "Export the report as a PDF, replacing the old file.", history: ["Clicked Export."], target: "replace"),
    ]),
    ProbeCase(id: "multi-reply", tag: "multi", steps: [
        ProbeStep(scene: "mail", goal: "Reply to Sam Benchley's message.", history: [], target: "row:Sam Benchley"),
        ProbeStep(scene: "mailSelected", goal: "Reply to Sam Benchley's message.", history: ["Opened Sam Benchley's message."], target: "reply"),
    ]),
    ProbeCase(id: "multi-menu-then-absent", tag: "multi", steps: [
        ProbeStep(scene: "menubar", goal: "Empty the trash.", history: [], target: nil),
    ]),
]

private struct StepResult { let verdict: VisionVerdict; let ms: Int; let raw: String }

private func ask(_ base: URL, _ body: Data) async -> (String, Int) {
    var request = URLRequest(url: base.appendingPathComponent("api/chat"), timeoutInterval: 120)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    let start = ContinuousClock.now
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("(no answer)", ms(ContinuousClock.now - start)) }
    let content = (object["message"] as? [String: Any])?["content"] as? String ?? "(error: \(object["error"] ?? "?"))"
    return (content, ms(ContinuousClock.now - start))
}

private func percentile(_ values: [Int], _ p: Double) -> Int {
    guard !values.isEmpty else { return 0 }
    let s = values.sorted()
    return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
}

@MainActor func visionProbe(_ args: [String]) async -> Int32 {
    var models: [String] = []
    var coordinates = VisionCoordinates.relative1000
    var only: String?
    var save: String?
    var verbose = false
    var nameFirst = false
    var rest = args
    while let flag = rest.first {
        rest.removeFirst()
        if flag == "--verbose" { verbose = true; continue }
        if flag == "--name-first" { nameFirst = true; continue }
        guard let value = rest.first else { usage() }
        rest.removeFirst()
        switch flag {
        case "--model": models.append(value)
        case "--coords": guard let c = VisionCoordinates(rawValue: value) else { usage() }; coordinates = c
        case "--only": only = value
        case "--save": save = value
        default: usage()
        }
    }
    let cfgURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nohands/config.json")
    let config = (try? AppConfig.load(from: try? Data(contentsOf: cfgURL), environment: ProcessInfo.processInfo.environment)) ?? AppConfig()
    if models.isEmpty { models = [config.resolvedLocalModel] }
    let base = config.ollamaBaseURL
    let scenes = buildScenes()
    if let save {
        try? FileManager.default.createDirectory(atPath: save, withIntermediateDirectories: true)
        for (name, scene) in scenes { try? scene.png.write(to: URL(fileURLWithPath: save).appendingPathComponent("\(name).png")) }
        print("wrote \(scenes.count) screens to \(save)")
    }
    let cases = probeCases.filter { only == nil || $0.tag == only || $0.id == only }
    print("vision-probe: \(cases.count) cases, \(cases.reduce(0) { $0 + $1.steps.count }) steps, \(Int(canvas.width))x\(Int(canvas.height)) px, "
          + "coordinates \(coordinates.rawValue)\(nameFirst ? ", target named first" : ""), \(base.absoluteString)")
    print("synthetic screens are easier than real apps: read every number as an upper bound")
    for model in models {
        // Warm the model (and its vision projector) so the first case is not timed with the load.
        let warm = await ask(base, VisionProbePrompt.ollamaBody(model: model, goal: "Click Export.", history: [],
                                                                png: scenes["export"]!.png, coordinates: coordinates, nameFirst: nameFirst))
        print("\n== \(model) (warm-up \(warm.1) ms)")
        var steps: [StepResult] = []
        var tags: [String: (right: Int, all: Int)] = [:]
        var multiRight = 0, multiAll = 0
        for c in cases {
            var allRight = true
            for (i, step) in c.steps.enumerated() {
                let scene = scenes[step.scene]!
                let (raw, took) = await ask(base, VisionProbePrompt.ollamaBody(model: model, goal: step.goal, history: step.history,
                                                                               png: scene.png, coordinates: coordinates, nameFirst: nameFirst))
                let answer = VisionAnswer.decode(raw, coordinates: coordinates, imageSize: canvas)
                let verdict = VisionVerdict.judge(answer, target: step.target.map { scene.targets[$0]! })
                steps.append(StepResult(verdict: verdict, ms: took, raw: raw))
                allRight = allRight && verdict.correct
                let tag = step.target == nil ? "absent" : (c.tag == "multi" ? "multi-step" : c.tag)
                tags[tag, default: (0, 0)].all += 1
                if verdict.correct { tags[tag, default: (0, 0)].right += 1 }
                if verbose || !verdict.correct {
                    let want = step.target.map { t in scene.targets[t].map { "\(t) \(Int($0.midX)),\(Int($0.midY))" } ?? t } ?? "not on screen"
                    print("  \(c.id)\(c.steps.count > 1 ? "#\(i + 1)" : ""): \(verdict.rawValue) (want \(want)) \(took) ms  \(raw.prefix(120))")
                }
            }
            if c.tag == "multi" { multiAll += 1; if allRight { multiRight += 1 } }
        }
        let flat = cases.flatMap(\.steps)
        let present = steps.indices.filter { flat[$0].target != nil }
        let absent = steps.indices.filter { flat[$0].target == nil }
        let hits = present.filter { steps[$0].verdict == .hit }.count
        let refused = absent.filter { steps[$0].verdict == .refused }.count
        let clickedAbsent = absent.filter { steps[$0].verdict == .clickedAbsent }.count
        let times = steps.map(\.ms)
        print("tag | right / steps")
        for (tag, n) in tags.sorted(by: { $0.key < $1.key }) { print("\(tag) | \(n.right) / \(n.all)") }
        print("grounding (target on screen): \(hits) / \(present.count) (\(present.isEmpty ? 0 : hits * 100 / present.count)%)")
        print("not on screen: refused \(refused) / \(absent.count), clicked anyway \(clickedAbsent)")
        print("multi-step sequences all right: \(multiRight) / \(multiAll)")
        print("false refusals \(steps.filter { $0.verdict == .falseRefusal }.count), misses \(steps.filter { $0.verdict == .miss }.count), "
              + "invalid \(steps.filter { $0.verdict == .invalid }.count)")
        print("latency p50 \(percentile(times, 0.5)) ms, p95 \(percentile(times, 0.95)) ms, max \(times.max() ?? 0) ms")
    }
    return 0
}

import Foundation
import CoreGraphics

/// The agent harness's pixel tools (plan V6): Claude's computer-use toolset, for what the element list cannot do (a
/// canvas, an Electron app with a thin Accessibility tree, a game, a custom control) and for a closer look at a small
/// target.
///
/// Why the server-defined toolset and not custom tools: the docs (computer-use tool page, read 2026-12-16) describe
/// the members as trained behaviour, with coordinates in the screenshot's pixels and `zoom` answered in the full
/// picture's space; a custom schema gets none of that. The cost is about 4,520 cached input tokens and nine member
/// tools on top of A2's 40. The toolset takes `configs`, so every keyboard member and the raw button members are
/// withheld: what is left only points, and the keyboard stays on `type_text` and `press_key`, where the shortcut and
/// typed-address guards see every key and every typed address.
///
/// Every member call decodes through `IntentDecoder.action(from:)` into the existing point actions (click, drag,
/// move_cursor, scroll), so it is mapped by `ScreenshotGeometry.mapPoints` against the turn's own frame and judged by
/// `PointClickGuard` exactly as a classic point click. `zoom` changes nothing on the Mac.
public enum PixelTools {
    public static let toolsetType = "computer_toolset_20260801"
    /// The `toolset_name` on each member call; every result echoes it.
    public static let toolsetName = "computer"

    /// The members offered, in the docs' order.
    public static let offered = ["zoom", "left_click", "right_click", "middle_click", "double_click", "triple_click",
                                 "left_click_drag", "mouse_move", "scroll"]
    /// The members withheld: the keyboard (a second, unguarded typing path), the raw button presses and the cursor
    /// read (no point in them for the guard to judge), `wait` (the agent's own `wait` tool covers it) and `screenshot`
    /// (every turn already carries the turn frame, and a mid-turn picture would be a second frame to point at).
    public static let withheld = ["screenshot", "left_mouse_down", "left_mouse_up", "cursor_position", "type", "key",
                                  "hold_key", "wait"]

    /// The halt text the docs require, exactly, for a member call after a failed one in the same turn.
    public static let haltText = "Not executed: an earlier computer action in this turn failed."

    /// The toolset's `tools` entry. Fixed, so it stays in the cached prefix.
    public static let definition: OrderedJSON = .object([
        ("type", .string(toolsetType)),
        ("configs", .object(withheld.map { ($0, .object([("enabled", .bool(false))])) })),
    ])

    static let noFrame = "no picture this turn: a point is only valid against the turn's own frame"

    /// One member call. `input` is the call's raw JSON text.
    public static func decode(name: String, input: String) -> ConversationCall {
        if withheld.contains(name) { return .rejected(refusalForWithheld(name)) }
        guard offered.contains(name) else { return .rejected("unknown computer tool") }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else {
            return .rejected("input was not a JSON object")
        }
        let allowed: Set<String>
        switch name {
        case "zoom": allowed = ["region"]
        case "left_click_drag": allowed = ["start_coordinate", "coordinate", "text"]
        case "mouse_move": allowed = ["coordinate"]
        case "scroll": allowed = ["scroll_direction", "scroll_amount", "coordinate", "text"]
        default: allowed = ["coordinate", "text"]
        }
        if let extra = o.keys.sorted().first(where: { !allowed.contains($0) && !(o[$0] is NSNull) }) {
            return .rejected("\(name) has no field \(SkillRejection.clean(extra))")
        }
        if let mods = o["text"] as? String, !mods.trimmingCharacters(in: .whitespaces).isEmpty {
            return .rejected("\(name) with held keys is not offered: press_key or the element tools instead")
        }
        func pair(_ key: String) -> CGPoint?? {
            guard let raw = o[key], !(raw is NSNull) else { return .some(nil) }
            guard let list = raw as? [Any], list.count == 2, let x = number(list[0]), let y = number(list[1]) else { return nil }
            return .some(CGPoint(x: x, y: y))
        }
        enum Got { case success(CGPoint), failure(String) }
        func point(_ key: String) -> Got {
            switch pair(key) {
            case nil: return .failure("\(key) of \(name) must be [x, y]")
            case .some(nil): return .failure("\(name) needs \(key)")
            case .some(.some(let p)): return .success(p)
            }
        }
        func act(_ object: [String: Any]) -> Action? { IntentDecoder.action(from: object) }
        func at(_ p: CGPoint) -> [String: Any] { ["target_kind": "point", "x": Double(p.x), "y": Double(p.y)] }

        switch name {
        case "zoom":
            guard let list = o["region"] as? [Any], list.count == 4 else { return .rejected("zoom needs region [x0, y0, x1, y1]") }
            let n = list.compactMap(number)
            guard n.count == 4 else { return .rejected("region of zoom must be four numbers") }
            guard n[2] > n[0], n[3] > n[1] else { return .rejected("region of zoom must have x1 > x0 and y1 > y0") }
            return .zoom(CGRect(x: n[0], y: n[1], width: n[2] - n[0], height: n[3] - n[1]))
        case "left_click_drag":
            let from: CGPoint, to: CGPoint
            switch (point("start_coordinate"), point("coordinate")) {
            case (.failure(let why), _), (_, .failure(let why)): return .rejected(why)
            case (.success(let a), .success(let b)): (from, to) = (a, b)
            }
            var object = at(to)
            object["kind"] = "drag"; object["from_x"] = Double(from.x); object["from_y"] = Double(from.y)
            return act(object).map { .actions([$0]) } ?? .rejected("left_click_drag could not be read")
        case "mouse_move":
            switch point("coordinate") {
            case .failure(let why): return .rejected(why)
            case .success(let p):
                return act(at(p).merging(["kind": "move_cursor"]) { $1 }).map { .actions([$0]) } ?? .rejected("mouse_move could not be read")
            }
        case "scroll":
            guard let direction = o["scroll_direction"] as? String, ["up", "down", "left", "right"].contains(direction) else {
                return .rejected("scroll needs scroll_direction up, down, left or right")
            }
            var object: [String: Any] = ["kind": "scroll", "direction": direction]
            if let amount = o["scroll_amount"], !(amount is NSNull) {
                guard let a = number(amount), a == a.rounded(), a >= 1 else { return .rejected("scroll_amount of scroll must be a whole number above 0") }
                object["amount"] = Int(min(a, 100))
            }
            guard let scroll = act(object) else { return .rejected("scroll could not be read") }
            switch pair("coordinate") {
            case nil: return .rejected("coordinate of scroll must be [x, y]")
            case .some(nil): return .actions([scroll])
            case .some(.some(let p)):
                // The wheel turns under the pointer: move it there first, as the point the guard and mapping see.
                guard let move = act(at(p).merging(["kind": "move_cursor"]) { $1 }) else { return .rejected("scroll could not be read") }
                return .actions([move, scroll])
            }
        default:
            let (button, count): (String, Int)
            switch name {
            case "right_click": (button, count) = ("right", 1)
            case "middle_click": (button, count) = ("middle", 1)
            case "double_click": (button, count) = ("left", 2)
            case "triple_click": (button, count) = ("left", 3)
            default: (button, count) = ("left", 1)
            }
            switch point("coordinate") {
            case .failure(let why):
                // The docs allow a click at the cursor; the cursor's place is not something the model was shown.
                return .rejected(o["coordinate"] == nil ? "\(name) needs coordinate: a click at the cursor is not offered" : why)
            case .success(let p):
                var object = at(p)
                object["kind"] = "click"; object["button"] = button; object["count"] = count
                return act(object).map { .actions([$0]) } ?? .rejected("\(name) could not be read")
            }
        }
    }

    static func refusalForWithheld(_ name: String) -> String {
        switch name {
        case "type", "key", "hold_key": "\(name) is not offered: type with type_text and press keys with press_key"
        case "screenshot": "screenshot is not offered: every turn brings a fresh picture; end the turn to see the screen"
        case "wait": "wait is not offered here: use the wait tool"
        default: "\(name) is not offered: use left_click_drag for a drag, or a click"
        }
    }

    /// A finite JSON number (a boolean is not one).
    static func number(_ v: Any) -> CGFloat? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return CGFloat(n.doubleValue)
    }

    // MARK: - zoom

    /// What a zoom captures: the region in global screen points, the image's pixel size and its cost in tokens.
    public struct ZoomPlan: Equatable, Sendable {
        public var screenRect: CGRect
        public var imageSize: CGSize
        public var tokens: Int
    }

    /// The zoom of `region` (the turn frame's pixels) on `shot`: a fresh capture of that part of the screen at the
    /// display's own pixels, scaled down only to fit the turn frame's long side (never up), so a small region costs a
    /// few hundred tokens and the largest about as much as a turn frame (1,288 px long side, about 1,330 tokens on a
    /// 16:10 display). V1's ring holds frames at the turn frame's size only, so it has nothing sharper to serve.
    /// Refused when the region leaves the frame or is on no display.
    public static func zoom(_ region: CGRect, shot: StepScreenshot, displays: [DisplaySpace]) -> Result<ZoomPlan, ZoomRefusal> {
        let size = shot.imageSize
        guard region.minX >= 0, region.minY >= 0, region.maxX <= size.width, region.maxY <= size.height else {
            return .failure(ZoomRefusal(reason: "region of zoom is outside the picture (\(Int(size.width))x\(Int(size.height)))"))
        }
        let a = ScreenshotGeometry.screenPoint(fromImage: region.origin, shot: shot)
        let b = ScreenshotGeometry.screenPoint(fromImage: CGPoint(x: region.maxX, y: region.maxY), shot: shot)
        let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        guard let display = displays.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) else {
            return .failure(ZoomRefusal(reason: "region of zoom is on no display"))
        }
        let image = ScreenshotGeometry.imageSize(window: rect.size, backingScale: display.scale, maxSide: TurnFrame.longSide)
        return .success(ZoomPlan(screenRect: rect, imageSize: image, tokens: TurnFrame.tokens(image)))
    }

    public struct ZoomRefusal: Error, Equatable, Sendable { public var reason: String }
}

extension ToolResult {
    /// This result as it answers `call`: a computer member's result echoes its `toolset_name`, and one that was not
    /// run because of an earlier failure carries the docs' exact halt text.
    public func answering(_ call: ToolCall) -> ToolResult {
        guard let set = call.toolset else { return self }
        var r = self
        r.toolset = set
        if r.isError, r.text == ToolResult.notRun { r.text = PixelTools.haltText }
        return r
    }
}

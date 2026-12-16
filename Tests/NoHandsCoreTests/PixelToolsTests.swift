import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

@Test func everyComputerMemberDecodesToTheClassicPointActionOrIsRefused() {
    // (member, input, what it must decode to; nil: refused)
    let table: [(String, String, ConversationCall?)] = [
        ("left_click", #"{"coordinate":[30,40]}"#, .actions([.click(.point(pt(30, 40)), button: .left, count: 1)])),
        ("right_click", #"{"coordinate":[30,40]}"#, .actions([.click(.point(pt(30, 40)), button: .right, count: 1)])),
        ("middle_click", #"{"coordinate":[30,40]}"#, .actions([.click(.point(pt(30, 40)), button: .middle, count: 1)])),
        ("double_click", #"{"coordinate":[30,40]}"#, .actions([.click(.point(pt(30, 40)), button: .left, count: 2)])),
        ("triple_click", #"{"coordinate":[30,40],"text":""}"#, .actions([.click(.point(pt(30, 40)), button: .left, count: 3)])),
        ("left_click_drag", #"{"start_coordinate":[10,20],"coordinate":[300,400]}"#, .actions([.drag(from: .point(pt(10, 20)), to: .point(pt(300, 400)))])),
        ("mouse_move", #"{"coordinate":[5,6]}"#, .actions([.moveCursor(.point(pt(5, 6)))])),
        // The wheel turns under the pointer: the point comes first, where the mapping and the guard see it.
        ("scroll", #"{"coordinate":[50,60],"scroll_direction":"down","scroll_amount":3}"#, .actions([.moveCursor(.point(pt(50, 60))), .scroll(.down, amount: 3)])),
        ("scroll", #"{"scroll_direction":"up"}"#, .actions([.scroll(.up, amount: 1)])),
        ("zoom", #"{"region":[100,200,400,350]}"#, .zoom(CGRect(x: 100, y: 200, width: 300, height: 150))),
        // Refused: a click with held keys, at the cursor, malformed points and regions, an extra field.
        ("left_click", #"{"coordinate":[30,40],"text":"super"}"#, nil),
        ("left_click", #"{}"#, nil),
        ("left_click", #"{"coordinate":[30]}"#, nil),
        ("left_click", #"{"coordinate":[true,4]}"#, nil),
        ("left_click", #"{"coordinate":[1,2],"button":"left"}"#, nil),
        ("left_click_drag", #"{"coordinate":[300,400]}"#, nil),
        ("scroll", #"{"scroll_direction":"sideways"}"#, nil),
        ("scroll", #"{"scroll_direction":"down","scroll_amount":0}"#, nil),
        ("zoom", #"{"region":[400,200,100,350]}"#, nil),
        ("zoom", #"{"region":[1,2,3]}"#, nil),
        // The withheld members: no second typing or key path, no raw button, no mid-turn screenshot.
        ("type", #"{"text":"youtube.com"}"#, nil),
        ("key", #"{"text":"cmd+q"}"#, nil),
        ("hold_key", #"{"text":"shift","duration":1}"#, nil),
        ("left_mouse_down", #"{}"#, nil),
        ("screenshot", #"{}"#, nil),
        ("cursor_position", #"{}"#, nil),
        ("wait", #"{"duration":1}"#, nil),
        ("unknown_member", #"{}"#, nil),
    ]
    for (name, input, want) in table {
        let got = PixelTools.decode(name: name, input: input)
        if let want { #expect(got == want, "\(name) \(input)") } else {
            guard case .rejected = got else { Issue.record("\(name) \(input) was not refused: \(got)"); continue }
        }
    }
}

@Test func theToolsetIsOfferedOnlyOnTheAgentHarnessWithEveryKeyboardMemberOff() throws {
    #expect(Set(PixelTools.offered).union(PixelTools.withheld).count == 17)
    #expect(Set(PixelTools.offered).isDisjoint(with: PixelTools.withheld))
    #expect(PixelTools.withheld.contains("type") && PixelTools.withheld.contains("key") && PixelTools.withheld.contains("hold_key"))
    let entry = PixelTools.definition.serialized
    #expect(entry.hasPrefix(#"{"type":"computer_toolset_20260801","configs":{"screenshot":{"enabled":false}"#))

    let classic = ConversationRequestBuilder(model: "m", effort: "low", harness: .native, agent: .classic, pixels: true)
    let off = ConversationRequestBuilder(agent: AgentSettings(pixelTools: false), harness: .native)
    let on = ConversationRequestBuilder(agent: AgentSettings(), harness: .native)
    #expect(!classic.tools.serialized.contains("computer_toolset") && !off.tools.serialized.contains("computer_toolset"))
    #expect(on.tools.serialized.hasSuffix(entry + "]"))
    #expect(on.systemText.hasSuffix(AgentPrompt.pixels) && !off.systemText.contains("# Pixel actions"))

    // Dispatch on (toolset, name): the agent's own scroll is not the member, and no harness without the toolset runs a member.
    let member = ToolCall(id: "a", name: "scroll", input: #"{"scroll_direction":"down"}"#, toolset: "computer")
    let own = ToolCall(id: "b", name: "scroll", input: #"{"direction":"down"}"#)
    #expect(on.decode(member) == .actions([.scroll(.down, amount: 1)]))
    #expect(on.decode(own) == .act(.scroll(.down, amount: 1), expect: nil))
    for builder in [classic, off] { guard case .rejected = builder.decode(member) else { Issue.record("member ran unoffered"); continue } }
    guard case .rejected = on.decode(ToolCall(id: "c", name: "left_click", input: "{}", toolset: "browser")) else {
        Issue.record("a browser member ran"); return
    }
}

@Test func aPixelPointMapsFromTheTurnFrameToTheScreenOrIsRefused() {
    // A Retina display left of the main one, shown as a 1288x806 frame (V2).
    let display = DisplaySpace(id: 2, frame: CGRect(x: -1512, y: 0, width: 1512, height: 946), scale: 2)
    let shot = TurnFrame.shot(jpeg: Data(), imageSize: TurnFrame.size(display), display: display, app: "Figma")
    func mapped(_ name: String, _ input: String) -> PointMapping? {
        guard case .actions(let actions) = PixelTools.decode(name: name, input: input) else { return nil }
        return ScreenshotGeometry.mapPoints(actions, shot: shot)
    }
    // The frame's centre is the display's centre.
    #expect(shot.imageSize == CGSize(width: 1288, height: 806))
    #expect(mapped("left_click", #"{"coordinate":[644,403]}"#) == .mapped([.click(.point(pt(-756, 473)), button: .left, count: 1)]))
    guard case .mapped(let scroll)? = mapped("scroll", #"{"coordinate":[0,0],"scroll_direction":"down"}"#) else { Issue.record("scroll"); return }
    #expect(scroll == [.moveCursor(.point(pt(-1512, 0))), .scroll(.down, amount: 1)])
    #expect(mapped("left_click", #"{"coordinate":[1289,10]}"#) == .refused(ScreenshotGeometry.outsideReason))
    #expect(mapped("left_click_drag", #"{"start_coordinate":[10,10],"coordinate":[10,900]}"#) == .refused(ScreenshotGeometry.outsideReason))
}

@Test func aPictureStillShowsTheSamePlaceOnlyWhileItsWindowOrDisplayIsUnchanged() {
    let window = StepScreenshot(jpeg: Data(), imageSize: CGSize(width: 800, height: 600), windowFrame: CGRect(x: 0, y: 25, width: 800, height: 600), app: "Safari")
    let live = TurnFrame.shot(jpeg: Data(), imageSize: CGSize(width: 1288, height: 806), display: DisplaySpace(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 946), scale: 2), app: "Safari")
    let main = CGRect(x: 0, y: 0, width: 1512, height: 946)
    let table: [(StepScreenshot, String, CGRect?, [CGRect], Bool)] = [
        (window, "Safari", CGRect(x: 1, y: 25, width: 800, height: 600), [], true),
        (window, "Safari", CGRect(x: 40, y: 25, width: 800, height: 600), [], false),
        (window, "Notes", CGRect(x: 0, y: 25, width: 800, height: 600), [], false),
        // The live frame shows the whole display: the window in front is not its rectangle (V2's frame was always refused).
        (live, "Safari", CGRect(x: 0, y: 25, width: 800, height: 600), [main], true),
        (live, "Safari", nil, [CGRect(x: 0, y: 0, width: 1728, height: 1117)], false),
        (live, "Safari", nil, [], false),
    ]
    for (shot, app, front, displays, want) in table {
        #expect(ScreenshotGeometry.stillShown(shot, frontApp: app, frontFrame: front, displays: displays) == want)
    }
}

@Test func aZoomIsAFreshRegionAtTheDisplaysOwnPixelsCappedAtTheFrameSize() {
    let retina = DisplaySpace(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2)
    let plain = DisplaySpace(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), scale: 1)
    let shot = TurnFrame.shot(jpeg: Data(), imageSize: TurnFrame.size(retina), display: retina, app: "Slack")
    let k = 1512.0 / shot.imageSize.width
    // (region in frame pixels, displays, the image size it captures; nil: refused)
    let table: [(CGRect, [DisplaySpace], CGSize?)] = [
        (CGRect(x: 100, y: 100, width: 200, height: 100), [retina], CGSize(width: (200 * k * 2).rounded(), height: (100 * k * 2).rounded())),
        (CGRect(x: 0, y: 0, width: shot.imageSize.width, height: shot.imageSize.height), [retina], shot.imageSize),
        (CGRect(x: 100, y: 100, width: 200, height: 100), [plain], nil),
        (CGRect(x: 1200, y: 100, width: 200, height: 100), [retina], nil),
    ]
    for (region, displays, want) in table {
        switch PixelTools.zoom(region, shot: shot, displays: displays) {
        case .success(let plan):
            #expect(plan.imageSize == want, "\(region)")
            #expect(plan.tokens == TurnFrame.tokens(plan.imageSize) && plan.tokens <= 4784)
        case .failure: #expect(want == nil, "\(region)")
        }
    }
}

@Test func aMemberCallGoesBackWithItsToolsetAndItsResultEchoesIt() {
    var stream = ConversationStream()
    let lines = [
        #"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t1","name":"left_click","toolset_name":"computer","input":{}}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"coordinate\":[1,2]}"}}"#,
        #"data: {"type":"content_block_stop","index":0}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":5}}"#,
        #"data: {"type":"message_stop"}"#,
    ]
    var end: TurnEnd?
    for line in lines { for case .end(let e) in stream.feed(line) { end = e } }
    #expect(end?.calls.first?.toolset == "computer")
    #expect(end?.content == [#"{"type":"tool_use","id":"t1","name":"left_click","toolset_name":"computer","input":{"coordinate":[1,2]}}"#])

    let call = ToolCall(id: "t1", name: "left_click", input: "{}", toolset: "computer")
    let skipped = ToolResult(id: "t1", text: ToolResult.notRun, isError: true).answering(call)
    #expect(ConversationTurns.block(skipped).serialized
            == #"{"type":"tool_result","tool_use_id":"t1","toolset_name":"computer","content":"Not executed: an earlier computer action in this turn failed.","is_error":true}"#)
    let zoomed = ToolResult(id: "t2", text: "zoomed", image: Data([1, 2])).answering(ToolCall(id: "t2", name: "zoom", input: "{}", toolset: "computer"))
    #expect(ConversationTurns.block(zoomed).serialized.contains(#""toolset_name":"computer","content":[{"type":"text","text":"zoomed"},{"type":"image""#))
    let own = ToolResult(id: "t3", text: ToolResult.notRun, isError: true)
    #expect(own.answering(ToolCall(id: "t3", name: "click", input: "{}")) == own)
}

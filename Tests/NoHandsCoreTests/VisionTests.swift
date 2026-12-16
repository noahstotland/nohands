import Testing
import Foundation
@testable import NoHandsCore

// The failure texts here are the ones ActionExecutor produces; TaskRunnerTests pins that they still match.
@Test func visionTriggerRule() {
    let cases: [(String?, [Action], Bool)] = [
        ("no element named 'x'", [], true),
        ("element changed, look again", [.click(.label(1), button: .left, count: 1)], true),
        (nil, [.look], true),
        ("point needs a screenshot: say look first", [], true),
        ("no label 3", [], false),
        (nil, [], false),
        ("point off screen", [], false),
    ]
    for (failure, actions, expected) in cases {
        #expect(VisionTrigger.wantsPicture(lastFailure: failure, lastActions: actions) == expected, "\(failure ?? "nil") \(actions)")
    }
}

@Test func lookDecodesAndSummarizes() throws {
    let step = try IntentDecoder.step(fromPayloadText: #"{"intent":"see","status":"continue","actions":[{"kind":"look"}]}"#)
    #expect(step.actions == [.look])
    #expect(ActionSummary.kinds(step.actions) == "[look]")
}

@Test func visionConfig() throws {
    func cfg(_ json: String) throws -> AppConfig { try AppConfig.load(from: Data(json.utf8), environment: [:]) }
    #expect(try cfg("{}").visionFallback == false)
    #expect(try cfg(#"{"visionFallback":true}"#).visionFallback == true)
    let rows: [(String, Bool)] = [
        (#"{"visionFallback":true,"anthropicAPIKey":"k","intentBackend":"claude"}"#, true),
        (#"{"visionFallback":true,"anthropicAPIKey":"k","intentBackend":"local"}"#, false),
        (#"{"visionFallback":true,"intentBackend":"claude"}"#, false),   // no key: backend is off
        (#"{"anthropicAPIKey":"k","intentBackend":"claude"}"#, false),   // flag off
    ]
    for (json, expected) in rows { #expect(try cfg(json).visionEnabled == expected, "\(json)") }
}

@Test func screenshotImageSize() {
    let rows: [(CGSize, CGFloat, CGSize)] = [
        (CGSize(width: 1600, height: 1000), 2, CGSize(width: 1200, height: 750)),   // Retina downscale, aspect kept
        (CGSize(width: 400, height: 300), 1, CGSize(width: 400, height: 300)),      // never upscaled
        (CGSize(width: 400, height: 300), 2, CGSize(width: 800, height: 600)),      // real pixels, under the cap
        (CGSize(width: 0.2, height: 5000), 1, CGSize(width: 1, height: 1200)),      // each side at least 1
    ]
    for (window, scale, expected) in rows {
        #expect(ScreenshotGeometry.imageSize(window: window, backingScale: scale) == expected, "\(window) @\(scale)")
    }
}

private func shot(frame: CGRect, size: CGSize) -> StepScreenshot {
    StepScreenshot(jpeg: Data(), imageSize: size, windowFrame: frame, app: "Safari")
}

@Test func screenshotPointMapping() {
    let rows: [(CGRect, CGSize, CGPoint, CGPoint)] = [
        (CGRect(x: 100, y: 50, width: 1600, height: 1000), CGSize(width: 1200, height: 750), CGPoint(x: 600, y: 375), CGPoint(x: 900, y: 550)),   // Retina
        (CGRect(x: 100, y: 50, width: 800, height: 600), CGSize(width: 800, height: 600), CGPoint(x: 10, y: 20), CGPoint(x: 110, y: 70)),       // 1:1
        (CGRect(x: -1440, y: 0, width: 1000, height: 500), CGSize(width: 500, height: 250), CGPoint(x: 0, y: 0), CGPoint(x: -1440, y: 0)),      // second screen, top-left
        (CGRect(x: -1440, y: 0, width: 1000, height: 500), CGSize(width: 500, height: 250), CGPoint(x: 500, y: 250), CGPoint(x: -440, y: 500)), // bottom-right
    ]
    for (frame, size, image, screen) in rows {
        let s = shot(frame: frame, size: size)
        #expect(ScreenshotGeometry.screenPoint(fromImage: image, shot: s) == screen)
        #expect(ScreenshotGeometry.imagePoint(fromScreen: screen, shot: s) == image)
    }
}

@Test func screenshotMapPoints() {
    let s = shot(frame: CGRect(x: 100, y: 100, width: 800, height: 400), size: CGSize(width: 400, height: 200))
    let click = { (p: CGPoint) in Action.click(.point(p), button: .left, count: 1) }
    let label = Action.click(.label(3), button: .left, count: 1)
    let rows: [([Action], PointMapping)] = [
        ([click(CGPoint(x: 10, y: 20))], .mapped([click(CGPoint(x: 120, y: 140))])),
        ([.moveCursor(.point(CGPoint(x: 400, y: 200)))], .mapped([.moveCursor(.point(CGPoint(x: 900, y: 500)))])),
        ([.drag(from: .point(CGPoint(x: 0, y: 0)), to: .point(CGPoint(x: 100, y: 50))), .wait(ms: 100)],
         .mapped([.drag(from: .point(CGPoint(x: 100, y: 100)), to: .point(CGPoint(x: 300, y: 200))), .wait(ms: 100)])),
        ([click(CGPoint(x: 401, y: 10))], .refused("point outside the screenshot")),
        ([click(CGPoint(x: 10, y: -1))], .refused("point outside the screenshot")),
        ([.wait(ms: 100), click(CGPoint(x: 10, y: 10))], .refused("point must be the step's first action")),
        ([click(CGPoint(x: 10, y: 10)), click(CGPoint(x: 20, y: 20))], .refused("point must be the step's first action")),
        ([label, .scroll(.down, amount: 3)], .mapped([label, .scroll(.down, amount: 3)])),
    ]
    for (actions, expected) in rows { #expect(ScreenshotGeometry.mapPoints(actions, shot: s) == expected, "\(actions)") }
}

private func visionRequest(_ vision: VisionInput?) -> StepRequest {
    var r = StepRequest(oneShot: "play it", context: IntentContext(frontmostApp: "Safari", mode: .command, labeledElements: [(1, "Play")]))
    r.vision = vision
    return r
}

@Test func claudeRequestWithVisionOff() throws {
    let shot = StepScreenshot(jpeg: Data([1, 2, 3]), imageSize: CGSize(width: 12, height: 8), windowFrame: .zero, app: "Safari")
    // JSONSerialization orders dictionary keys differently from one call to the next, so compare the bytes with
    // the keys sorted: any added field, block or schema kind changes them.
    func canonical(_ builder: ClaudeRequestBuilder, _ r: StepRequest) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: builder.body(request: r))
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    let plain = try canonical(ClaudeRequestBuilder(model: "m"), visionRequest(nil))
    // The default builder and an explicit `vision: false` one are the same, and a request that carries a picture
    // or a reason still sends nothing extra: no pixels leave with the flag off.
    let off = ClaudeRequestBuilder(model: "m", vision: false)
    #expect(try canonical(off, visionRequest(nil)) == plain)
    #expect(try canonical(off, visionRequest(.image(shot))) == plain)
    #expect(try canonical(off, visionRequest(.unavailable("x"))) == plain)
    let text = String(decoding: plain, as: UTF8.self)
    #expect(!text.contains("\"look\"") && !text.contains("Screenshot") && !text.contains("image/jpeg"))
}

@Test func claudeRequestWithVision() throws {
    let shot = StepScreenshot(jpeg: Data([1, 2, 3, 250]), imageSize: CGSize(width: 12, height: 8), windowFrame: .zero, app: "Safari")
    func parse(_ r: StepRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: ClaudeRequestBuilder(model: "m", vision: true).body(request: r)) as? [String: Any])
    }
    func content(_ o: [String: Any]) throws -> [[String: Any]] {
        try #require(((o["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]])
    }
    func kinds(_ o: [String: Any]) throws -> [String] {
        let format = try #require((o["output_config"] as? [String: Any])?["format"] as? [String: Any])
        let schema = try #require(format["schema"] as? [String: Any])
        let items = try #require(((schema["properties"] as? [String: Any])?["actions"] as? [String: Any])?["items"] as? [String: Any])
        let branches = try #require(items["anyOf"] as? [[String: Any]])
        return branches.flatMap { ((($0["properties"] as? [String: Any])?["kind"]) as? [String: Any])?["enum"] as? [String] ?? [] }
    }

    let withImage = try parse(visionRequest(.image(shot)))
    let blocks = try content(withImage)
    let images = blocks.filter { $0["type"] as? String == "image" }
    #expect(images.count == 1 && blocks.last?["type"] as? String == "image")
    #expect(images.first?["source"] as? NSDictionary == ["type": "base64", "media_type": "image/jpeg", "data": shot.jpeg.base64EncodedString()] as NSDictionary)
    let texts = blocks.compactMap { $0["text"] as? String }.joined()
    #expect(texts.contains("Screenshot: attached below, 12x8 pixels"))
    #expect(texts.range(of: "Screenshot:")!.lowerBound < texts.range(of: "Request:")!.lowerBound)
    let system = try #require((withImage["system"] as? [[String: Any]])?.first?["text"] as? String)
    #expect(system.contains(IntentSchema.visionRules))
    #expect(try kinds(withImage).contains("look"))

    let unavailable = try parse(visionRequest(.unavailable("screen capture failed")))
    #expect(try content(unavailable).allSatisfy { $0["type"] as? String == "text" })
    #expect(try content(unavailable).compactMap { $0["text"] as? String }.joined().contains("Screenshot: unavailable (screen capture failed)."))

    // Offered kinds do not depend on the request, so the cached prefix is stable across steps.
    #expect(try kinds(parse(visionRequest(nil))).contains("look"))
    #expect(!IntentSchema.kinds.contains("look"))
}

// MARK: - The agent's turn frame (V2)

/// Each display's turn frame: AppKit's frame flipped to global top-left points, the frame's size, its token cost, and
/// a point the model picks (whole image pixels) landing back within half an image pixel of where it was aimed.
@Test func aTurnFramePointRoundTripsOnEveryKindOfDisplay() {
    let mainHeight: CGFloat = 956   // a Retina MacBook Air (1470x956 points) is the main display
    // (display, AppKit frame, scale, expected global frame, frame size, tokens)
    let rows: [(String, CGRect, CGFloat, CGRect, CGSize, Int)] = [
        ("retina main", CGRect(x: 0, y: 0, width: 1470, height: 956), 2,
         CGRect(x: 0, y: 0, width: 1470, height: 956), CGSize(width: 1288, height: 838), 1380),
        ("non-retina left", CGRect(x: -1920, y: 0, width: 1920, height: 1080), 1,
         CGRect(x: -1920, y: -124, width: 1920, height: 1080), CGSize(width: 1288, height: 725), 1196),
        ("non-retina above", CGRect(x: 0, y: 956, width: 2560, height: 1440), 1,
         CGRect(x: 0, y: -1440, width: 2560, height: 1440), CGSize(width: 1288, height: 725), 1196),
        ("scaled more space", CGRect(x: 1470, y: 0, width: 1800, height: 1169), 2,
         CGRect(x: 1470, y: -213, width: 1800, height: 1169), CGSize(width: 1288, height: 836), 1380),
        ("small non-retina, never upscaled", CGRect(x: -1280, y: 956, width: 1280, height: 800), 1,
         CGRect(x: -1280, y: -800, width: 1280, height: 800), CGSize(width: 1280, height: 800), 1334),
    ]
    for (name, appKit, scale, global, size, tokens) in rows {
        let d = DisplaySpace(id: 7, appKitFrame: appKit, mainHeight: mainHeight, scale: scale)
        #expect(d.frame == global, "\(name)")
        let frameSize = TurnFrame.size(d)
        #expect(frameSize == size && TurnFrame.tokens(frameSize) == tokens, "\(name): \(frameSize)")
        let shot = TurnFrame.shot(jpeg: Data(), imageSize: frameSize, display: d, app: "Safari")
        let tolerance = CGPoint(x: d.frame.width / frameSize.width / 2 + 1e-6, y: d.frame.height / frameSize.height / 2 + 1e-6)
        // Corners, the centre, the menu bar (captured, not cropped) and an odd point.
        let aims = [CGPoint(x: d.frame.minX, y: d.frame.minY), CGPoint(x: d.frame.maxX - 0.5, y: d.frame.maxY - 0.5),
                    CGPoint(x: d.frame.midX, y: d.frame.midY), CGPoint(x: d.frame.minX + 40, y: d.frame.minY + 12),
                    CGPoint(x: d.frame.minX + 333.3, y: d.frame.minY + 777.7)]
        for aim in aims {
            let p = ScreenshotGeometry.imagePoint(fromScreen: aim, shot: shot)
            let picked = CGPoint(x: p.x.rounded(), y: p.y.rounded())
            guard case .mapped(let actions) = ScreenshotGeometry.mapPoints([.click(.point(picked), button: .left, count: 1)], shot: shot),
                  case .click(.point(let landed), _, _) = actions[0] else {
                Issue.record("\(name): \(aim) refused")
                continue
            }
            #expect(abs(landed.x - aim.x) <= tolerance.x && abs(landed.y - aim.y) <= tolerance.y, "\(name): \(aim) landed at \(landed)")
        }
    }
}

@Test func aWindowsTurnFrameIsTheDisplayHoldingMostOfIt() {
    let main = DisplaySpace(id: 1, frame: CGRect(x: 0, y: 0, width: 1470, height: 956), scale: 2)
    let left = DisplaySpace(id: 2, frame: CGRect(x: -1920, y: -124, width: 1920, height: 1080), scale: 1)
    let rows: [(CGRect, UInt32?)] = [
        (CGRect(x: 100, y: 100, width: 800, height: 600), 1),
        (CGRect(x: -700, y: 0, width: 800, height: 600), 2),    // mostly on the left display
        (CGRect(x: -100, y: 0, width: 800, height: 600), 1),    // mostly on the main one
        (CGRect(x: 5000, y: 0, width: 800, height: 600), nil),  // on none
    ]
    for (window, expected) in rows {
        #expect(TurnFrame.display(for: window, in: [main, left])?.id == expected, "\(window)")
    }
}

/// A point click on a display frame reaches the point-click guard at the mapped screen point: a window's close button
/// there is refused as it is from a window picture, and the Screenshot line says what the picture shows.
@Test func aTurnFramePointClickIsJudgedWhereItLands() throws {
    let d = DisplaySpace(id: 2, frame: CGRect(x: -1920, y: -124, width: 1920, height: 1080), scale: 1)
    let size = TurnFrame.size(d)
    let shot = TurnFrame.shot(jpeg: Data([1]), imageSize: size, display: d, app: "Safari")
    let closeBox = CGRect(x: -1900, y: -100, width: 14, height: 14)   // a window's close button on the left display
    func hitTest(_ p: CGPoint) -> [PointHit] {
        closeBox.insetBy(dx: -1, dy: -1).contains(p) ? [.element(HitElement(role: "AXButton", subrole: "AXCloseButton"))]
            : [.element(HitElement(role: "AXGroup"))]
    }
    for (aim, refused) in [(CGPoint(x: closeBox.midX, y: closeBox.midY), true), (CGPoint(x: -1000, y: 300), false)] {
        let p = ScreenshotGeometry.imagePoint(fromScreen: aim, shot: shot)
        guard case .mapped(let actions) = ScreenshotGeometry.mapPoints([.click(.point(CGPoint(x: p.x.rounded(), y: p.y.rounded())), button: .left, count: 1)], shot: shot),
              case .click(.point(let landed), _, _) = actions[0] else { Issue.record("refused"); continue }
        let verdict = PointClickGuard.verdict([PointClickGuard.hits(known: nil, at: landed, hitTest: hitTest)], goal: "type hello", pointLike: true)
        if case .refuse = verdict { #expect(refused, "\(aim)") } else { #expect(!refused && verdict == .run, "\(aim)") }
    }
    let window = StepScreenshot(jpeg: Data([1]), imageSize: CGSize(width: 12, height: 8), windowFrame: .zero, app: "Safari")
    for (vision, line) in [(window, "12x8 pixels, the focused window only."), (shot, "1288x725 pixels, the whole display the focused window is on.")] {
        #expect(ClaudeRequestBuilder.userBlocks(request: visionRequest(.image(vision))).joined().contains("Screenshot: attached below, \(line)"))
    }
}

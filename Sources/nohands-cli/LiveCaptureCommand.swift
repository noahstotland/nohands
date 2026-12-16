import Foundation
import NoHandsCore
import NoHandsMac

// `nohands-cli live-capture [--seconds N]` (plan V1): runs the live-view stream alone on the display under the
// focused window for N seconds (default 10) and prints what it cost, the same line the app logs when a task's stream
// stops. Frames stay in memory and are dropped at the end; nothing is written or shown.

@MainActor func liveCapture(_ args: [String]) async -> Int32 {
    var seconds = 10.0
    if args.count == 2, args[0] == "--seconds", let n = Double(args[1]), n > 0, n <= 600 { seconds = n } else if !args.isEmpty { usage() }
    guard Permissions.screenRecordingGranted() else {
        print("live view: Screen Recording is not granted to this terminal (System Settings > Privacy & Security > Screen & System Audio Recording)")
        return 1
    }
    let capture = LiveCapture()
    capture.onStop = { print($0) }
    let display = LiveCapture.display(containing: AXQuery().focusedWindowFrame())
    guard await capture.start(display: display) else {
        print("live view: the stream did not start")
        return 1
    }
    print("live view: capturing display \(display.map(String.init) ?? "main") for \(Int(seconds)) s")
    try? await Task.sleep(for: .seconds(seconds))
    let held = capture.store.freshest().map { "\($0.width)x\($0.height)" } ?? "none"
    print("live view: newest frame \(held)")
    capture.stop()
    print("live view: buffer empty after stop: \(capture.store.isEmpty)")
    return 0
}

import AppKit
import Foundation
import NoHandsCore
import NoHandsMac

/// `nohands-cli mcp` (plan F10): an MCP server on stdin and stdout, one JSON-RPC message a line, in this process.
/// `MCPServer` decides everything; this reads lines, does the Mac work and writes replies. Only protocol messages go
/// to stdout; the one log line goes to stderr. The grants are the calling terminal's, and nothing reaches the
/// running app.
@MainActor func mcpServe() async throws {
    let config = try loadConfig()
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    let server = MCPServer(version: version, policy: config.skillPolicy)
    let session = MCPSession(config: config)
    Log.err("nohands mcp: serving on stdin/stdout with this terminal's grants")
    func write(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
    var buffer: [UInt8] = []
    for try await byte in FileHandle.standardInput.bytes {
        guard byte == 0x0A else { buffer.append(byte); continue }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: true)
        switch server.handle(line) {
        case .none: break
        case .reply(let out): write(out)
        case .work(let id, let work):
            let (text, isError) = await session.run(work)
            write(MCPServer.result(id: id, text: text, isError: isError))
        }
    }
}

/// The Mac side of one MCP session: one executor (with its HUD), made at the first call that needs it.
@MainActor final class MCPSession {
    static let noAccessibility = "failed: Accessibility is not granted to the app running nohands-cli mcp: allow it in "
        + "System Settings > Privacy & Security > Accessibility"
    let config: AppConfig
    private var made: (executor: ActionExecutor, harness: (any DesktopHarness)?)?

    init(config: AppConfig) { self.config = config }

    private func executor() async -> (executor: ActionExecutor, harness: (any DesktopHarness)?) {
        if let made { return made }
        let harness = await loadHarness(config, quiet: true)
        let executor = ActionExecutor(input: synth, ax: AXQuery(), overlay: OverlayController(), config: config, harness: harness)
        made = (executor, harness)
        return (executor, harness)
    }

    func run(_ work: MCPWork) async -> (String, Bool) {
        switch work {
        case .skill(let call):
            // No consent object: a call that needs a yes or a draft is refused by the runner too.
            let result = await executor().executor.skills.run(call, consent: nil)
            return MCPServer.status(result, skill: call.name)
        case .actions(let actions):
            guard Permissions.accessibilityGranted(prompt: false) else { return (Self.noAccessibility, true) }
            if let failure = await executor().executor.execute(actions) { return ("failed: \(failure)", true) }
            return ("done: \(actions)", false)
        case .observe:
            guard Permissions.accessibilityGranted(prompt: false) else { return (Self.noAccessibility, true) }
            let harness = await executor().harness
            let query = AXQuery(budget: .milliseconds(1000), maxNodes: 6000)
            _ = query.actionableElements()   // exposes a Chromium page tree, which appears soon after
            try? await Task.sleep(for: .milliseconds(500))
            let observer = ScreenObserver(ax: query, maxElements: config.observedElementCap, harness: harness,
                                          snapshotTimeoutMs: config.agentDesktopSnapshotMs)
            let probed = harness != nil ? await observer.probe() : false
            let (obs, _, _) = await observer.observe(mode: .command, overlay: .none, harnessKind: probed ? .agentDesktop : .native)
            let request = StepRequest(goal: "-", step: 1, maxSteps: 12, history: [], observation: obs)
            return (ClaudeRequestBuilder.userMessage(request: request), false)
        }
    }
}

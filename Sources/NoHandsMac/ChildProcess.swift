import Foundation
import NoHandsCore
import os

/// Runs a child by absolute path with an argument array: no shell, stdin closed, stdout and stderr together, killed at
/// the deadline. Blocks a GCD thread, never the caller's actor or the cooperative pool.
enum ChildProcess {
    /// `stopOnCancel`: a cancelled task (a spoken stop) terminates the child at once instead of waiting for it or the
    /// deadline. Off by default, so a child that is mid-send is not cut short.
    static func run(_ path: String, _ arguments: [String], deadline: Duration, stopOnCancel: Bool = false) async -> ChildResult {
        // The child's pid once started; -1 before start, 0 once cancelled before it started.
        let pid = OSAllocatedUnfairLock(initialState: Int32(-1))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ChildResult, Never>) in
                DispatchQueue.global().async {
                    continuation.resume(returning: runBlocking(path, arguments, deadline: deadline, pid: stopOnCancel ? pid : nil))
                }
            }
        } onCancel: {
            guard stopOnCancel else { return }
            pid.withLock { p in
                if p > 0 { kill(p, SIGTERM) } else { p = 0 }
            }
        }
    }

    private static func runBlocking(_ path: String, _ arguments: [String], deadline: Duration,
                                    pid: OSAllocatedUnfairLock<Int32>? = nil) -> ChildResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        // Drained while the child runs, so output past the pipe's buffer cannot stall it.
        let collected = OSAllocatedUnfairLock(initialState: Data())
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { collected.withLock { $0.append(chunk) } }
        }
        // Started under the lock when cancellable, so a cancel either sees the pid or stops the start.
        let ran: Bool
        if let pid {
            ran = pid.withLock { p in
                guard p != 0, (try? process.run()) != nil else { return false }
                p = process.processIdentifier
                return true
            }
        } else {
            ran = (try? process.run()) != nil
        }
        guard ran else {
            pipe.fileHandleForReading.readabilityHandler = nil
            return .couldNotStart
        }
        let seconds = Double(deadline.components.seconds)
        let timedOut = exited.wait(timeout: .now() + seconds) == .timedOut
        if timedOut {
            // The output is thrown away, so nothing drains after this: a child that outlives SIGTERM is killed, and
            // waiting for end of output could hold the pipeline (and `stop`) behind it.
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            pipe.fileHandleForReading.readabilityHandler = nil
            return .timedOut
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd() { collected.withLock { $0.append(rest) } }
        let text = String(decoding: collected.withLock { $0 }, as: UTF8.self)
        return .exited(Int(process.terminationStatus), text)
    }
}

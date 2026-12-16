import Foundation
import NoHandsCore

/// The corrections log (NH-267): watches each command the command log gets and, when one corrects the one before it
/// (`Correction.detect`), keeps the pair in `~/.config/nohands/corrections.json` (folder 700, file 600). Off unless
/// `correctionLog` is true. Text only, never sent anywhere; `nohands-cli corrections` reads it. A missing, corrupt or
/// unwritable file never stops anything.
@MainActor public final class CorrectionLogStore {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nohands/corrections.json")
    }

    /// Read from the file at the first correction, so a Mac with the log off never opens it.
    public private(set) var log: CorrectionLog?
    /// False: nothing is watched or kept. Pairs already in the file stay until `nohands-cli corrections clear`.
    public var isRecording: Bool {
        didSet { if !isRecording { previous = nil } }
    }

    private let url: URL
    private var previous: CommandLogEntry?
    private var lastWrite: Task<Void, Never>?

    public init(url: URL = CorrectionLogStore.defaultURL, isRecording: Bool = false) {
        self.url = url
        self.isRecording = isRecording
    }

    /// Looks at the command after the last one; keeps the pair when it is a correction. Never waits for the write.
    public func observe(_ entry: CommandLogEntry) {
        guard isRecording else { return }
        defer { previous = entry }
        guard let correction = Correction.detect(previous: previous, next: entry) else { return }
        var log: CorrectionLog
        if let kept = self.log {
            log = kept
        } else {
            do { log = CorrectionLog.decode(try ConfigFile.readPrivateFile(at: url)) } catch {
                PipelineLog.warning("corrections: could not read the file, starting empty", detail: "\(error)")
                log = CorrectionLog()
            }
        }
        log.append(correction)
        self.log = log
        PipelineLog.info("corrections: kept one (\(correction.how.rawValue))")
        let data: Data
        do { data = try log.encoded() } catch { return }
        let url = self.url, before = lastWrite
        lastWrite = Task.detached {
            await before?.value
            do { try ConfigFile.writePrivateFile(data, at: url) } catch {
                PipelineLog.warning("corrections: could not write the file", detail: "\(error)")
            }
        }
    }

    /// Waits for the writes queued so far (tests).
    func flushed() async { await lastWrite?.value }
}

import Foundation
import NoHandsCore

/// The enrolled voice print in `~/.config/nohands/voiceprint.json` (folder 700, file 600, replaced atomically, like the
/// other files there). It holds 192 numbers and a phrase count: no audio, no words.
public enum VoicePrintStore {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/nohands/voiceprint.json")
    }

    /// The saved print, or nil when there is none or it does not pass `VoicePrint.decode` (a damaged file turns
    /// verification off; it is left on disk for the user to delete or replace).
    public static func load(from url: URL = defaultURL) -> VoicePrint? {
        do {
            // Read no more than a valid print can be: a larger file is refused by `decode` without being read whole.
            guard let data = try ConfigFile.readRegularFile(url.path, limit: VoicePrint.maxBytes + 1)?.data else { return nil }
            guard let print = VoicePrint.decode(data) else {
                PipelineLog.warning("voice print unreadable: speaker verification is off until you enroll again")
                return nil
            }
            return print
        } catch {
            PipelineLog.warning("voice print not read", detail: "\(error)")
            return nil
        }
    }

    public static func save(_ print: VoicePrint, to url: URL = defaultURL) throws {
        try ConfigFile.writePrivateFile(print.encoded(), at: url)
    }

    /// Deletes the file. True when there was one. A symlink at the path is removed, never followed.
    @discardableResult
    public static func delete(at url: URL = defaultURL) throws -> Bool {
        guard unlink(url.path) == 0 else {
            if errno == ENOENT { return false }
            throw ConfigFile.SaveError.writeFailed(ConfigFile.errnoCode())
        }
        return true
    }
}

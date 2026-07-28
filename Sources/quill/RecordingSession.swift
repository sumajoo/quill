import Foundation

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them). An in-progress manifest makes written audio
/// discoverable after a crash; a clean stop replaces it with meta.json.
final class RecordingSession {
    enum SessionError: Error, CustomStringConvertible {
        case missingManifest

        var description: String {
            "recording stopped without an active recovery manifest"
        }
    }

    let dir: URL
    let startedAt = Date()

    private let mic = MicRecorder()
    private let system = SystemAudioRecorder()
    private var manifest: RecordingManifestWriter?

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, suffixed on
    /// collision) without starting capture yet.
    init(root: URL) throws {
        let base = Self.folderFormat.string(from: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        dir = candidate
    }

    /// Write the recovery manifest before capture starts, then start both
    /// tracks. A known start failure discards the manifest so it is not
    /// mistaken for a process crash on the next launch.
    func start() throws {
        let manifest = try RecordingManifestWriter.begin(in: dir, startedAt: startedAt)
        self.manifest = manifest

        do {
            try system.start(
                writingTo: dir.appendingPathComponent(RecordingTrack.system.fileName)
            ) { date in
                manifest.recordFirstBuffer(for: .system, at: date)
            }
            try mic.start(
                writingTo: dir.appendingPathComponent(RecordingTrack.mic.fileName)
            ) { date in
                manifest.recordFirstBuffer(for: .mic, at: date)
            }
        } catch {
            mic.stop()
            system.stop()
            manifest.discard()
            self.manifest = nil
            throw error
        }
    }

    /// Stop both tracks and atomically write meta.json. If finalization fails,
    /// recording.json stays behind so the next launch can retry recovery.
    func stop() throws {
        mic.stop()
        system.stop()

        var firstBufferAt: [RecordingTrack: Date] = [:]
        if let date = mic.firstBufferAt { firstBufferAt[.mic] = date }
        if let date = system.firstBufferAt { firstBufferAt[.system] = date }

        guard let manifest else { throw SessionError.missingManifest }
        defer { self.manifest = nil }
        try manifest.finalize(endedAt: Date(), firstBufferAt: firstBufferAt)
    }
}

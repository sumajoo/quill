import AVFoundation
import Foundation
import Testing

@testable import quill

struct SessionRecoveryTests {
    @Test("A clean stop finalizes metadata and removes the recovery manifest")
    func cleanStopFinalizesManifest() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        let started = Date(timeIntervalSince1970: 1_700_000_000)
        let micStarted = started.addingTimeInterval(0.125)
        let systemStarted = started.addingTimeInterval(0.375)
        let writer = try RecordingManifestWriter.begin(
            in: session,
            startedAt: started
        )
        writer.recordFirstBuffer(for: .mic, at: micStarted)
        writer.recordFirstBuffer(for: .system, at: systemStarted)

        try writer.finalize(
            endedAt: started.addingTimeInterval(65),
            firstBufferAt: [:]
        )

        #expect(fileExists("recording.json", in: session) == false)
        #expect(fileExists("recording.lock", in: session) == false)
        let metadata = try json(named: "meta.json", in: session)
        #expect(metadata["duration_seconds"] as? Int == 65)
        let offsets = metadata["start_offset_ms"] as? [String: Int]
        #expect(offsets?["mic"] == 0)
        #expect(offsets?["system"] == 250)
        #expect(metadata["recovered_after_crash"] == nil)
    }

    @Test("A failed clean finalization leaves the recovery manifest")
    func failedFinalizationLeavesManifest() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        let writer = try RecordingManifestWriter.begin(
            in: session,
            startedAt: Date()
        )
        try FileManager.default.createDirectory(
            at: session.appendingPathComponent("meta.json", isDirectory: true),
            withIntermediateDirectories: true
        )

        do {
            try writer.finalize(endedAt: Date(), firstBufferAt: [:])
            Issue.record("Expected finalization over a meta.json directory to fail.")
        } catch {
            // Expected: the in-progress manifest must remain the recovery marker.
        }

        #expect(fileExists("recording.json", in: session))
        #expect(fileExists("recording.lock", in: session))
    }

    @Test("An orphaned session recovers every track that still has audio")
    func orphanedSessionIsRecovered() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        let started = Date(timeIntervalSinceNow: -60)
        try RecordingManifest(
            startedAt: started,
            firstBufferAt: [
                .mic: started.addingTimeInterval(0.1),
                .system: started.addingTimeInterval(0.3),
            ]
        ).write(to: session)
        try writeAudio(named: RecordingTrack.mic.fileName, in: session)
        try writeAudio(named: RecordingTrack.system.fileName, in: session)

        let recovered = SessionRecovery.recoverInterrupted(in: session.deletingLastPathComponent())

        #expect(recovered.count == 1)
        #expect(recovered.first?.lastPathComponent == session.lastPathComponent)
        #expect(fileExists("recording.json", in: session) == false)
        #expect(fileExists("recording.lock", in: session) == false)
        let metadata = try json(named: "meta.json", in: session)
        #expect(metadata["recovered_after_crash"] as? Bool == true)
        #expect(metadata["recovered_at"] as? String != nil)
        let files = metadata["files"] as? [String: String]
        #expect(files?.count == 2)
        let offsets = metadata["start_offset_ms"] as? [String: Int]
        #expect(offsets?["mic"] == 0)
        #expect(offsets?["system"] == 200)
    }

    @Test("Recovery preserves a usable track when its companion was lost")
    func recoveryPreservesOneSurvivingTrack() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        try RecordingManifest(
            startedAt: Date(timeIntervalSinceNow: -30)
        ).write(to: session)
        try writeAudio(named: RecordingTrack.mic.fileName, in: session)

        let recovered = SessionRecovery.recoverInterrupted(in: session.deletingLastPathComponent())

        #expect(recovered.count == 1)
        #expect(recovered.first?.lastPathComponent == session.lastPathComponent)
        let metadata = try json(named: "meta.json", in: session)
        let files = metadata["files"] as? [String: String]
        #expect(files == ["mic": "mic.caf"])
    }

    @Test("A recording with a live advisory lock is never recovered")
    func activeSessionIsUntouched() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        let writer = try RecordingManifestWriter.begin(in: session, startedAt: Date())
        try writeAudio(named: RecordingTrack.mic.fileName, in: session)

        let recovered = withExtendedLifetime(writer) {
            SessionRecovery.recoverInterrupted(in: session.deletingLastPathComponent())
        }

        #expect(recovered.isEmpty)
        #expect(fileExists("recording.json", in: session))
        #expect(fileExists("recording.lock", in: session))
        #expect(fileExists("meta.json", in: session) == false)
    }

    @Test("Malformed and empty interrupted sessions stay untouched")
    func invalidSessionsAreUntouched() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-recovery-\(UUID().uuidString)", isDirectory: true)
        let malformed = root.appendingPathComponent("malformed", isDirectory: true)
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("{".utf8).write(to: malformed.appendingPathComponent("recording.json"))
        try RecordingManifest(
            startedAt: Date()
        ).write(to: empty)

        let recovered = SessionRecovery.recoverInterrupted(in: root)

        #expect(recovered.isEmpty)
        #expect(fileExists("recording.json", in: malformed))
        #expect(fileExists("recording.json", in: empty))
        #expect(fileExists("meta.json", in: malformed) == false)
        #expect(fileExists("meta.json", in: empty) == false)
    }

    @Test("A completed session discards a stale recovery sidecar")
    func completedSessionDiscardsStaleManifest() throws {
        let session = try makeSessionDirectory()
        defer { try? FileManager.default.removeItem(at: session) }

        try RecordingManifest(
            startedAt: Date()
        ).write(to: session)
        try Data("{}".utf8).write(to: session.appendingPathComponent("meta.json"))

        let recovered = SessionRecovery.recoverInterrupted(in: session.deletingLastPathComponent())

        #expect(recovered.isEmpty)
        #expect(fileExists("recording.json", in: session) == false)
        #expect(fileExists("meta.json", in: session))
    }

    private func makeSessionDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("quill-recovery-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("2026.07.28-1200", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func writeAudio(named name: String, in directory: URL) throws {
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            ),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160)
        else {
            Issue.record("Couldn't create the test audio format.")
            return
        }
        buffer.frameLength = 160
        let audio = try AVAudioFile(
            forWriting: directory.appendingPathComponent(name),
            settings: format.settings
        )
        try audio.write(from: buffer)
    }

    private func json(named name: String, in directory: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        return try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
    }

    private func fileExists(_ name: String, in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path)
    }
}

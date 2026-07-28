import Darwin
import Foundation

enum RecordingTrack: String, CaseIterable, Codable {
    case mic
    case system

    var fileName: String {
        switch self {
        case .mic: "mic.caf"
        case .system: "system.caf"
        }
    }

    var speaker: String {
        switch self {
        case .mic: "me"
        case .system: "them"
        }
    }
}

/// Temporary on-disk state for a recording that has not stopped cleanly yet.
/// `meta.json` remains the completion marker for post-processing.
struct RecordingManifest: Codable {
    static let fileName = "recording.json"
    static let schemaVersion = 1

    let schemaVersion: Int
    let startedAt: Date
    let files: [RecordingTrack: String]
    var firstBufferAt: [RecordingTrack: Date]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case startedAt = "started"
        case files
        case firstBufferAt = "first_buffer_at"
    }

    init(
        startedAt: Date,
        files: [RecordingTrack: String] = Dictionary(
            uniqueKeysWithValues: RecordingTrack.allCases.map { ($0, $0.fileName) }
        ),
        firstBufferAt: [RecordingTrack: Date] = [:]
    ) {
        schemaVersion = Self.schemaVersion
        self.startedAt = startedAt
        self.files = files
        self.firstBufferAt = firstBufferAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)

        let started = try container.decode(String.self, forKey: .startedAt)
        guard let startedAt = Self.date(from: started) else {
            throw DecodingError.dataCorruptedError(
                forKey: .startedAt,
                in: container,
                debugDescription: "Expected an ISO-8601 date."
            )
        }
        self.startedAt = startedAt

        let encodedFiles = try container.decode([String: String].self, forKey: .files)
        files = try Self.trackMap(
            encodedFiles,
            codingKey: .files,
            container: container
        )

        let encodedFirstBuffers = try container.decodeIfPresent(
            [String: String].self,
            forKey: .firstBufferAt
        ) ?? [:]
        let firstBufferStrings = try Self.trackMap(
            encodedFirstBuffers,
            codingKey: .firstBufferAt,
            container: container
        )
        var firstBufferAt: [RecordingTrack: Date] = [:]
        for (track, value) in firstBufferStrings {
            guard let date = Self.date(from: value) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .firstBufferAt,
                    in: container,
                    debugDescription: "Expected ISO-8601 first-buffer dates."
                )
            }
            firstBufferAt[track] = date
        }
        self.firstBufferAt = firstBufferAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(Self.string(from: startedAt), forKey: .startedAt)
        try container.encode(Self.stringKeys(files), forKey: .files)
        try container.encode(
            Self.stringKeys(firstBufferAt.mapValues { Self.string(from: $0) }),
            forKey: .firstBufferAt
        )
    }

    static func read(from directory: URL) throws -> RecordingManifest {
        let data = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func write(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(
            to: directory.appendingPathComponent(Self.fileName),
            options: .atomic
        )
    }

    private static func trackMap<Value>(
        _ values: [String: Value],
        codingKey: CodingKeys,
        container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [RecordingTrack: Value] {
        var result: [RecordingTrack: Value] = [:]
        for (key, value) in values {
            guard let track = RecordingTrack(rawValue: key) else {
                throw DecodingError.dataCorruptedError(
                    forKey: codingKey,
                    in: container,
                    debugDescription: "Unknown recording track \(key)."
                )
            }
            result[track] = value
        }
        return result
    }

    private static func stringKeys<Value>(
        _ values: [RecordingTrack: Value]
    ) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
    }

    private static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func date(from value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }
}

/// The stable `meta.json` document shared by clean stops and crash recovery.
struct SessionMetadataDocument: Encodable {
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Int
    let files: [RecordingTrack: String]
    let startOffsetMilliseconds: [RecordingTrack: Int]
    let recoveredAfterCrash: Bool?
    let recoveredAt: Date?

    enum CodingKeys: String, CodingKey {
        case startedAt = "started"
        case endedAt = "ended"
        case durationSeconds = "duration_seconds"
        case files
        case startOffsetMilliseconds = "start_offset_ms"
        case recoveredAfterCrash = "recovered_after_crash"
        case recoveredAt = "recovered_at"
    }

    static func make(
        startedAt: Date,
        endedAt: Date,
        files: [RecordingTrack: String],
        firstBufferAt: [RecordingTrack: Date],
        recoveredAt: Date? = nil
    ) -> SessionMetadataDocument {
        let trackStarts = files.keys.map { firstBufferAt[$0] ?? startedAt }
        let earliestTrackStart = trackStarts.min() ?? startedAt
        let offsets = Dictionary(uniqueKeysWithValues: files.keys.map { track in
            let trackStart = firstBufferAt[track] ?? startedAt
            return (
                track,
                max(0, Int(trackStart.timeIntervalSince(earliestTrackStart) * 1_000))
            )
        })
        let safeEnd = max(endedAt, startedAt)

        return SessionMetadataDocument(
            startedAt: startedAt,
            endedAt: safeEnd,
            durationSeconds: max(0, Int(safeEnd.timeIntervalSince(startedAt))),
            files: files,
            startOffsetMilliseconds: offsets,
            recoveredAfterCrash: recoveredAt.map { _ in true },
            recoveredAt: recoveredAt
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endedAt, forKey: .endedAt)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encode(
            Dictionary(uniqueKeysWithValues: files.map { ($0.key.rawValue, $0.value) }),
            forKey: .files
        )
        try container.encode(
            Dictionary(
                uniqueKeysWithValues: startOffsetMilliseconds.map {
                    ($0.key.rawValue, $0.value)
                }
            ),
            forKey: .startOffsetMilliseconds
        )
        try container.encodeIfPresent(recoveredAfterCrash, forKey: .recoveredAfterCrash)
        try container.encodeIfPresent(recoveredAt, forKey: .recoveredAt)
    }

    func write(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(
            to: directory.appendingPathComponent("meta.json"),
            options: .atomic
        )
    }
}

/// An advisory lock identifies a live recorder without relying on reusable
/// process IDs. The kernel releases it automatically if quill crashes.
final class RecordingLock {
    static let fileName = "recording.lock"

    enum LockError: Error, CustomStringConvertible {
        case heldByAnotherProcess
        case unavailable(Int32)

        var description: String {
            switch self {
            case .heldByAnotherProcess:
                return "recording lock is held by another process"
            case .unavailable(let code):
                return "recording lock unavailable (errno \(code))"
            }
        }
    }

    private let url: URL
    private var descriptor: Int32

    private init(url: URL, descriptor: Int32) {
        self.url = url
        self.descriptor = descriptor
    }

    static func acquire(in directory: URL) throws -> RecordingLock {
        let url = directory.appendingPathComponent(fileName)
        let descriptor = Darwin.open(
            url.path,
            O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK,
            S_IRUSR | S_IWUSR
        )
        guard descriptor >= 0 else {
            let code = errno
            if code == EWOULDBLOCK || code == EAGAIN {
                throw LockError.heldByAnotherProcess
            }
            throw LockError.unavailable(code)
        }
        return RecordingLock(url: url, descriptor: descriptor)
    }

    func release(removingFile: Bool) {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
        if removingFile {
            try? FileManager.default.removeItem(at: url)
        }
    }

    deinit {
        release(removingFile: false)
    }
}

/// Serializes small manifest updates away from Core Audio's realtime threads.
final class RecordingManifestWriter: @unchecked Sendable {
    private let directory: URL
    private let lock: RecordingLock
    private let queue = DispatchQueue(label: "com.digimata.quill.recording-manifest")
    private var manifest: RecordingManifest
    private var acceptsUpdates = true

    private init(directory: URL, lock: RecordingLock, manifest: RecordingManifest) {
        self.directory = directory
        self.lock = lock
        self.manifest = manifest
    }

    static func begin(
        in directory: URL,
        startedAt: Date
    ) throws -> RecordingManifestWriter {
        let lock = try RecordingLock.acquire(in: directory)
        let manifest = RecordingManifest(startedAt: startedAt)
        do {
            try manifest.write(to: directory)
        } catch {
            lock.release(removingFile: true)
            throw error
        }
        return RecordingManifestWriter(directory: directory, lock: lock, manifest: manifest)
    }

    func recordFirstBuffer(for track: RecordingTrack, at date: Date) {
        queue.async { [self] in
            guard acceptsUpdates else { return }
            manifest.firstBufferAt[track] = date
            do {
                try manifest.write(to: directory)
            } catch {
                Self.report("couldn't update \(RecordingManifest.fileName): \(error)")
            }
        }
    }

    func finalize(
        endedAt: Date,
        firstBufferAt: [RecordingTrack: Date]
    ) throws {
        try queue.sync {
            acceptsUpdates = false
            manifest.firstBufferAt.merge(firstBufferAt) { _, latest in latest }
            let metadata = SessionMetadataDocument.make(
                startedAt: manifest.startedAt,
                endedAt: endedAt,
                files: manifest.files,
                firstBufferAt: manifest.firstBufferAt
            )
            try metadata.write(to: directory)
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(RecordingManifest.fileName)
            )
            lock.release(removingFile: true)
        }
    }

    func discard() {
        queue.sync {
            acceptsUpdates = false
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(RecordingManifest.fileName)
            )
            lock.release(removingFile: true)
        }
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("recording manifest: \(message)\n".utf8))
    }
}

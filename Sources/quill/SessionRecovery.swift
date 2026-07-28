import AVFoundation
import Foundation

enum SessionRecovery {
    static func recoverInterrupted(in root: URL) -> [URL] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ) else { return [] }

        var recovered: [URL] = []
        for directory in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = directory.appendingPathComponent(RecordingManifest.fileName)
            guard fileManager.fileExists(atPath: manifestURL.path) else { continue }

            let lock: RecordingLock
            do {
                lock = try RecordingLock.acquire(in: directory)
            } catch RecordingLock.LockError.heldByAnotherProcess {
                writeToStandardError(
                    directory,
                    "recovery skipped: recording is still active"
                )
                continue
            } catch {
                logToSession(directory, "recovery skipped: couldn't acquire lock (\(error))")
                continue
            }
            defer { lock.release(removingFile: true) }

            let metaURL = directory.appendingPathComponent("meta.json")
            if fileManager.fileExists(atPath: metaURL.path) {
                try? fileManager.removeItem(at: manifestURL)
                continue
            }

            let manifest: RecordingManifest
            do {
                manifest = try RecordingManifest.read(from: directory)
            } catch {
                logToSession(
                    directory,
                    "recovery skipped: unreadable \(RecordingManifest.fileName) (\(error))"
                )
                continue
            }

            guard manifest.schemaVersion == RecordingManifest.schemaVersion else {
                logToSession(
                    directory,
                    "recovery skipped: unsupported manifest schema \(manifest.schemaVersion)"
                )
                continue
            }

            let survivingFiles = manifest.files.filter { _, fileName in
                isSafeFileName(fileName)
                    && audioHasFrames(directory.appendingPathComponent(fileName))
            }
            guard !survivingFiles.isEmpty else {
                logToSession(directory, "recovery skipped: no readable audio frames")
                continue
            }

            let endedAt = survivingFiles.values.compactMap { fileName -> Date? in
                guard let attributes = try? fileManager.attributesOfItem(
                    atPath: directory.appendingPathComponent(fileName).path
                ) else { return nil }
                return attributes[.modificationDate] as? Date
            }.max() ?? manifest.startedAt
            let recoveredAt = Date()
            let metadata = SessionMetadataDocument.make(
                startedAt: manifest.startedAt,
                endedAt: endedAt,
                files: survivingFiles,
                firstBufferAt: manifest.firstBufferAt,
                recoveredAt: recoveredAt
            )

            do {
                try metadata.write(to: directory)
                try? fileManager.removeItem(at: manifestURL)
                logToSession(
                    directory,
                    "recovered interrupted recording with \(survivingFiles.count) track(s)"
                )
                recovered.append(directory)
            } catch {
                logToSession(directory, "recovery failed: couldn't write meta.json (\(error))")
            }
        }
        return recovered
    }

    private static func audioHasFrames(_ url: URL) -> Bool {
        guard let audio = try? AVAudioFile(forReading: url) else { return false }
        return audio.length > 0
    }

    private static func isSafeFileName(_ fileName: String) -> Bool {
        !fileName.isEmpty && URL(fileURLWithPath: fileName).lastPathComponent == fileName
    }

    private static func logToSession(_ directory: URL, _ message: String) {
        writeToStandardError(directory, message)
        SessionLog.append(message, to: directory)
    }

    private static func writeToStandardError(_ directory: URL, _ message: String) {
        FileHandle.standardError.write(Data(
            "\(directory.lastPathComponent): \(message)\n".utf8
        ))
    }
}

import AppKit
import CoreAudio
import Foundation

struct AudioApplication: Hashable, Identifiable, Sendable {
    let bundleIdentifier: String
    let name: String

    var id: String { bundleIdentifier }
}

struct AudioProcessSnapshot: Equatable, Sendable {
    let objectID: AudioObjectID
    let application: AudioApplication
}

enum AudioProcessGrouping {
    static func applications(in snapshots: [AudioProcessSnapshot]) -> [AudioApplication] {
        var applications: [String: AudioApplication] = [:]
        for snapshot in snapshots {
            applications[snapshot.application.bundleIdentifier] = snapshot.application
        }
        return applications.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func processObjectIDs(
        for applications: [AudioApplication],
        in snapshots: [AudioProcessSnapshot]
    ) -> [AudioObjectID] {
        let selectedBundleIdentifiers = Set(applications.map(\.bundleIdentifier))
        return snapshots
            .filter {
                selectedBundleIdentifiers.contains($0.application.bundleIdentifier)
            }
            .map(\.objectID)
            .sorted()
    }
}

enum AudioApplicationPaths {
    static func outermostApplicationURL(in url: URL) -> URL? {
        let components = url.standardizedFileURL.pathComponents
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else {
            return nil
        }
        return URL(
            fileURLWithPath: NSString.path(
                withComponents: Array(components.prefix(through: index))
            ),
            isDirectory: true
        )
    }
}

enum SystemAudioCaptureSelection: Sendable {
    case allSystem
    case applications([AudioApplication], processObjectIDs: [AudioObjectID])

    var metadata: [String: Any] {
        switch self {
        case .allSystem:
            return ["mode": "all_system"]
        case .applications(let applications, _):
            return [
                "mode": "applications",
                "applications": applications.map { application in
                    [
                        "name": application.name,
                        "bundle_identifier": application.bundleIdentifier,
                    ]
                },
            ]
        }
    }
}

@MainActor
enum AudioProcessCatalog {
    enum CatalogError: Error, CustomStringConvertible {
        case processListUnavailable(OSStatus)
        case applicationsUnavailable([String])

        var description: String {
            switch self {
            case .processListUnavailable(let status):
                return "couldn't list audio applications (OSStatus \(status))"
            case .applicationsUnavailable(let names):
                let joinedNames = names.joined(separator: ", ")
                return names.count == 1
                    ? "\(joinedNames) isn't currently available for audio capture"
                    : "\(joinedNames) aren't currently available for audio capture"
            }
        }
    }

    static func applications() throws -> [AudioApplication] {
        AudioProcessGrouping.applications(in: try snapshots())
    }

    static func selection(
        for applications: [AudioApplication]
    ) throws -> SystemAudioCaptureSelection {
        guard !applications.isEmpty else { return .allSystem }

        let snapshots = try snapshots()
        let unavailableApplications = applications.filter { application in
            !snapshots.contains {
                $0.application.bundleIdentifier == application.bundleIdentifier
            }
        }
        guard unavailableApplications.isEmpty else {
            throw CatalogError.applicationsUnavailable(
                unavailableApplications.map(\.name)
            )
        }
        let processObjectIDs = AudioProcessGrouping.processObjectIDs(
            for: applications,
            in: snapshots
        )
        return .applications(
            applications,
            processObjectIDs: processObjectIDs
        )
    }

    private static func snapshots() throws -> [AudioProcessSnapshot] {
        try audioProcessObjectIDs().compactMap { objectID in
            guard
                let processID = processID(for: objectID),
                processID != ProcessInfo.processInfo.processIdentifier,
                let runningApplication = NSRunningApplication(processIdentifier: processID),
                let application = application(for: runningApplication)
            else { return nil }
            return AudioProcessSnapshot(objectID: objectID, application: application)
        }
    }

    private static func audioProcessObjectIDs() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        )
        guard status == noErr else { throw CatalogError.processListUnavailable(status) }

        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        guard count > 0 else { return [] }

        var objectIDs = Array(
            repeating: AudioObjectID(kAudioObjectUnknown),
            count: count
        )
        status = objectIDs.withUnsafeMutableBufferPointer { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &size,
                buffer.baseAddress!
            )
        }
        guard status == noErr else { throw CatalogError.processListUnavailable(status) }
        return objectIDs
    }

    private static func processID(for objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processID = pid_t()
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &size,
            &processID
        )
        return status == noErr ? processID : nil
    }

    private static func application(
        for runningApplication: NSRunningApplication
    ) -> AudioApplication? {
        guard let bundleURL = runningApplication.bundleURL else { return nil }
        let applicationURL =
            AudioApplicationPaths.outermostApplicationURL(in: bundleURL)
            ?? bundleURL
        let bundleIdentifier =
            Bundle(url: applicationURL)?.bundleIdentifier
            ?? runningApplication.bundleIdentifier
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }

        let displayName = FileManager.default.displayName(atPath: applicationURL.path)
        let name = displayName.isEmpty
            ? runningApplication.localizedName ?? bundleIdentifier
            : displayName
        return AudioApplication(bundleIdentifier: bundleIdentifier, name: name)
    }
}

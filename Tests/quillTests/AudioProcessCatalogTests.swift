import CoreAudio
import Testing

@testable import quill

struct AudioProcessCatalogTests {
    @Test
    func groupsHelperProcessesUnderOneApplication() {
        let browser = AudioApplication(
            bundleIdentifier: "com.example.browser",
            name: "Example Browser"
        )
        let meeting = AudioApplication(
            bundleIdentifier: "com.example.meeting",
            name: "Meeting"
        )
        let snapshots = [
            AudioProcessSnapshot(objectID: 30, application: browser),
            AudioProcessSnapshot(objectID: 10, application: meeting),
            AudioProcessSnapshot(objectID: 20, application: browser),
        ]

        #expect(
            AudioProcessGrouping.applications(in: snapshots)
                == [browser, meeting]
        )
        #expect(
            AudioProcessGrouping.processObjectIDs(
                for: [browser, meeting],
                in: snapshots
            ) == [10, 20, 30]
        )
    }

    @Test
    func resolvesBrowserHelpersToTheirOutermostApplication() {
        let helper = URL(
            fileURLWithPath:
                "/Applications/Example Browser.app/Contents/Frameworks/"
                + "Example Browser Helper.app"
        )

        #expect(
            AudioApplicationPaths.outermostApplicationURL(in: helper)?.path
                == "/Applications/Example Browser.app"
        )
    }

    @Test
    func recordsTheSelectedCaptureScopeInMetadata() {
        let application = AudioApplication(
            bundleIdentifier: "com.example.meeting",
            name: "Meeting"
        )
        let secondApplication = AudioApplication(
            bundleIdentifier: "com.example.browser",
            name: "Browser"
        )
        let metadata = SystemAudioCaptureSelection.applications(
            [application, secondApplication],
            processObjectIDs: [42]
        ).metadata

        #expect(metadata["mode"] as? String == "applications")
        let applications = metadata["applications"] as? [[String: String]]
        #expect(applications?.count == 2)
        #expect(
            applications?.first?["bundle_identifier"]
                == "com.example.meeting"
        )
        #expect(
            SystemAudioCaptureSelection.allSystem.metadata["mode"] as? String
                == "all_system"
        )
    }
}

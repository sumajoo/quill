import AppKit

@MainActor
private final class CaptureSourceCheckbox: NSButton {
    let bundleIdentifier: String?

    init(
        title: String,
        bundleIdentifier: String?,
        target: AnyObject,
        action: Selector
    ) {
        self.bundleIdentifier = bundleIdentifier
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        setButtonType(.switch)
        font = NSFont.menuFont(ofSize: 0)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }
}

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let stateLabel: NSMenuItem
    private let transcriptionLabel: NSMenuItem
    private let captureSourceItem: NSMenuItem
    private let captureSourceMenu: NSMenu
    private let toggleItem: NSMenuItem
    private var captureApplications: [AudioApplication] = []
    private var selectedCaptureApplications: [AudioApplication] = []

    var onToggle: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onQuit: (() -> Void)?
    var onMenuWillOpen: (() -> Void)?
    var onCaptureSourcesChanged: (([AudioApplication]) -> Void)?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        stateLabel = NSMenuItem(title: "idle", action: nil, keyEquivalent: "")
        transcriptionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        captureSourceItem = NSMenuItem(
            title: "Capture audio from",
            action: nil,
            keyEquivalent: ""
        )
        captureSourceMenu = NSMenu()
        toggleItem = NSMenuItem(
            title: "Start recording",
            action: #selector(toggleClicked),
            keyEquivalent: "r"
        )
        super.init()

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        stateLabel.isEnabled = false
        menu.addItem(stateLabel)

        transcriptionLabel.isEnabled = false
        transcriptionLabel.isHidden = true
        menu.addItem(transcriptionLabel)

        menu.addItem(.separator())

        captureSourceItem.submenu = captureSourceMenu
        menu.addItem(captureSourceItem)
        menu.addItem(toggleItem)

        let openFolder = NSMenuItem(
            title: "Open recordings folder",
            action: #selector(openFolderClicked),
            keyEquivalent: "o"
        )
        menu.addItem(openFolder)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit quill",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        for item in [toggleItem, openFolder, quit] {
            item.target = self
        }

        statusItem.menu = menu
        updateCaptureSources([], selected: [])

        if let button = statusItem.button {
            let image = Self.featherImage()
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect recording state in the icon tint and menu item titles. The
    /// menu bar shows only the feather (red while recording); the elapsed
    /// counter lives in the menu's state label. Call once a second while
    /// recording.
    func update(recording: Bool, elapsed: String?) {
        stateLabel.title = recording ? "● recording · \(elapsed ?? "0:00")" : "idle"
        toggleItem.title = recording ? "Stop recording" : "Start recording"
        captureSourceItem.isEnabled = !recording
        statusItem.button?.contentTintColor = recording ? .systemRed : nil
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. Independent of recording state — a new recording
    /// can run while the last one transcribes.
    func updateTranscription(_ text: String?) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
    }

    func updateCaptureSources(
        _ applications: [AudioApplication],
        selected: [AudioApplication]
    ) {
        captureApplications = applications
        selectedCaptureApplications = selected
        captureSourceMenu.removeAllItems()

        addCaptureSourceCheckbox(
            title: "All system audio",
            bundleIdentifier: nil,
            state: selected.isEmpty ? .on : .off
        )

        if !applications.isEmpty {
            captureSourceMenu.addItem(.separator())
        }
        for application in applications {
            addCaptureSourceCheckbox(
                title: application.name,
                bundleIdentifier: application.bundleIdentifier,
                state: selected.contains {
                    $0.bundleIdentifier == application.bundleIdentifier
                } ? .on : .off
            )
        }

        let unavailableSelections = selected.filter { selectedApplication in
            !applications.contains {
                $0.bundleIdentifier == selectedApplication.bundleIdentifier
            }
        }
        if !unavailableSelections.isEmpty {
            captureSourceMenu.addItem(.separator())
            for application in unavailableSelections {
                addCaptureSourceCheckbox(
                    title: "\(application.name) (unavailable)",
                    bundleIdentifier: application.bundleIdentifier,
                    state: .on,
                    isEnabled: false
                )
            }
        } else if applications.isEmpty {
            captureSourceMenu.addItem(.separator())
            let empty = NSMenuItem(
                title: "No audio applications available",
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            captureSourceMenu.addItem(empty)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        onMenuWillOpen?()
    }

    // Inlined Lucide feather SVG. Keeping it in source means the executable
    // has no separate resource bundle to install alongside it — true
    // single-binary.
    private static let featherSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" \
    viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" \
    stroke-linecap="round" stroke-linejoin="round">\
    <path d="M12.67 19a2 2 0 0 0 1.416-.588l6.154-6.172a6 6 0 0 0-8.49-8.49L5.586 9.914A2 2 0 0 0 5 11.328V18a1 1 0 0 0 1 1z"/>\
    <path d="M16 8 2 22"/>\
    <path d="M17.5 15H9"/>\
    </svg>
    """

    private static func featherImage() -> NSImage? {
        guard let data = featherSVG.data(using: .utf8),
              let image = NSImage(data: data)
        else { return nil }
        // Menu-bar status icons are nominally 18pt tall; size the SVG to match.
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    @objc private func toggleClicked() { onToggle?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func quitClicked() { onQuit?() }

    private func addCaptureSourceCheckbox(
        title: String,
        bundleIdentifier: String?,
        state: NSControl.StateValue,
        isEnabled: Bool = true
    ) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let checkbox = CaptureSourceCheckbox(
            title: title,
            bundleIdentifier: bundleIdentifier,
            target: self,
            action: #selector(captureSourceCheckboxClicked)
        )
        checkbox.state = state
        checkbox.isEnabled = isEnabled

        let leadingPadding: CGFloat = 8
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        checkbox.frame = NSRect(
            x: leadingPadding,
            y: row.bounds.minY,
            width: row.bounds.width - leadingPadding,
            height: row.bounds.height
        )
        checkbox.autoresizingMask = [.width]
        row.addSubview(checkbox)
        item.view = row
        captureSourceMenu.addItem(item)
    }

    private func updateCaptureSourceCheckboxes() {
        for item in captureSourceMenu.items {
            guard let checkbox =
                item.view?.subviews.first as? CaptureSourceCheckbox
            else {
                continue
            }
            guard let bundleIdentifier = checkbox.bundleIdentifier else {
                checkbox.state = selectedCaptureApplications.isEmpty ? .on : .off
                continue
            }
            checkbox.state = selectedCaptureApplications.contains {
                $0.bundleIdentifier == bundleIdentifier
            } ? .on : .off
        }
    }

    @objc private func captureSourceCheckboxClicked(
        _ sender: CaptureSourceCheckbox
    ) {
        guard let bundleIdentifier = sender.bundleIdentifier else {
            selectedCaptureApplications = []
            updateCaptureSourceCheckboxes()
            onCaptureSourcesChanged?([])
            return
        }
        guard let application = captureApplications.first(where: {
            $0.bundleIdentifier == bundleIdentifier
        }) else {
            updateCaptureSourceCheckboxes()
            return
        }

        if sender.state == .on {
            selectedCaptureApplications.removeAll {
                $0.bundleIdentifier == bundleIdentifier
            }
            selectedCaptureApplications.append(application)
        } else {
            selectedCaptureApplications.removeAll {
                $0.bundleIdentifier == bundleIdentifier
            }
        }
        updateCaptureSourceCheckboxes()
        onCaptureSourcesChanged?(selectedCaptureApplications)
    }
}

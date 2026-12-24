import AppKit

/// Supplies the metadata the standard macOS About panel displays.
protocol AboutMetadataProviding {
    var applicationName: String { get }
    var applicationVersion: String { get }
    /// Names the code this app was built from, which its version alone does not between two releases.
    var build: String { get }
}

/// Retrieves values from an application's Info.plist without exposing bundle-global state to tests.
protocol BundleInfoReading {
    func object(forInfoDictionaryKey key: String) -> Any?
}

extension Bundle: BundleInfoReading {}

/// Reads About-panel metadata from the application's bundle.
struct BundleAboutMetadata: AboutMetadataProviding {
    private let bundle: BundleInfoReading

    init(bundle: BundleInfoReading = Bundle.main) {
        self.bundle = bundle
    }

    var applicationName: String {
        bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? ProcessInfo.processInfo.processName
    }

    var applicationVersion: String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? ""
    }

    /// The commit that `scripts/package.sh` built from, marked when the checkout had other changes too.
    ///
    /// Any other build, such as one from Xcode, has an empty value there and says so.
    var build: String {
        let commit = bundle.object(forInfoDictionaryKey: "ClipboardTTSCommit") as? String ?? ""
        return commit.isEmpty ? "development build" : commit
    }
}

/// Presents About information without coupling the Settings view to AppKit's global application.
protocol AboutPanelPresenting {
    /// Shows the panel for `applicationName`.
    ///
    /// `applicationVersion` is the marketing version, which every build of a release shares. `build` names the code
    /// that this one was built from, or says that it is a development build.
    func showAbout(applicationName: String, applicationVersion: String, build: String)
}

/// Opens macOS's standard About panel with application bundle metadata.
struct StandardAboutPanelPresenter: AboutPanelPresenting {
    private let licenseURL: URL?

    init(bundle: Bundle = .main) {
        licenseURL = bundle.url(forResource: "LICENSE", withExtension: nil)
    }

    /// Orders AppKit's standard panel to the front, with `build` in brackets after `applicationVersion`.
    func showAbout(applicationName: String, applicationVersion: String, build: String) {
        // NSApplication is main-isolated; callers present from the main queue, so run there
        // synchronously and keep the same-thread behavior the panel had before this hop existed.
        let present: @MainActor @Sendable () -> Void = {
            NSApplication.shared.orderFrontStandardAboutPanel(
                options: self.aboutPanelOptions(applicationName: applicationName, applicationVersion: applicationVersion, build: build)
            )
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(present)
        } else {
            DispatchQueue.main.async(execute: present)
        }
    }

    /// Returns the standard panel options, including a navigable link to the bundled license.
    ///
    /// AppKit shows them as "Version 1.0 (build)". Without `.version` it would show `CFBundleVersion`, which is
    /// the same in every build of this app.
    func aboutPanelOptions(applicationName: String,
                           applicationVersion: String,
                           build: String) -> [NSApplication.AboutPanelOptionKey: Any] {
        let credits = NSMutableAttributedString(
            string: "Licensed under the GNU Affero General Public License v3. See the included LICENSE file."
        )
        let licenseRange = (credits.string as NSString).range(of: "LICENSE")
        if let licenseURL {
            credits.addAttribute(.link, value: licenseURL, range: licenseRange)
        }
        return [
            .applicationName: applicationName,
            .applicationVersion: applicationVersion,
            .version: build,
            .credits: credits
        ]
    }
}

/// Routes the Settings About command through bundle metadata to a panel presenter.
struct AboutAction {
    private let metadata: AboutMetadataProviding
    private let presenter: AboutPanelPresenting

    init(metadata: AboutMetadataProviding = BundleAboutMetadata(),
         presenter: AboutPanelPresenting = StandardAboutPanelPresenter()) {
        self.metadata = metadata
        self.presenter = presenter
    }

    func showAbout() {
        presenter.showAbout(
            applicationName: metadata.applicationName,
            applicationVersion: metadata.applicationVersion,
            build: metadata.build
        )
    }
}

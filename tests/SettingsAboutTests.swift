import XCTest
import AppKit
@testable import ClipboardTTSApp

/// Covers the About panel's metadata, its options, and the action that presents them, with no
/// manager, session, or hosted view.
final class SettingsAboutTests: XCTestCase {
    func testDefaultBundleAboutMetadataReadsHostedApplicationInfoDictionary() throws {
        // WHY: The shipped About action must use the generated app bundle rather than a test-only
        // metadata source, so changing Info.plist metadata is reflected without source edits.
        let expectedName = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        let expectedVersion = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let metadata = BundleAboutMetadata()

        XCTAssertEqual(metadata.applicationName, expectedName)
        XCTAssertEqual(metadata.applicationVersion, expectedVersion)
        // The key must reach the bundle, or a packaged app could never name its commit. No test is packaged.
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "ClipboardTTSCommit") as? String, "")
        XCTAssertEqual(metadata.build, "development build")
    }

    func testAPackagedAppNamesItsCommitAndAnyOtherBuildSaysItHasNone() {
        // WHY: Every build between two releases has the same version, so only the commit tells which code an
        // installed copy runs. An empty pair of brackets, or a build number of 1, would look like an answer.
        let cases: [(value: Any?, build: String)] = [
            ("94c25df270b0", "94c25df270b0"), ("94c25df270b0-modified", "94c25df270b0-modified"),
            ("", "development build"), (nil, "development build"), (7, "development build")
        ]
        for (value, build) in cases {
            let metadata = BundleAboutMetadata(bundle: BundleInfoStub(values: ["ClipboardTTSCommit": value as Any, "CFBundleVersion": "1"]))
            XCTAssertEqual(metadata.build, build)
        }
    }

    func testBundleAboutMetadataReadsNameAndMarketingVersionFromInfoDictionary() {
        // WHY: The standard About panel must receive release metadata from the app bundle, so a
        // source-level version string cannot silently diverge from the packaged Info.plist.
        let metadata = BundleAboutMetadata(bundle: BundleInfoStub(values: [
            "CFBundleName": "Metadata Clipboard TTS",
            "CFBundleShortVersionString": "9.4"
        ]))

        XCTAssertEqual(metadata.applicationName, "Metadata Clipboard TTS")
        XCTAssertEqual(metadata.applicationVersion, "9.4")
    }

    func testAboutActionPassesInjectedBundleMetadataWithoutPresentingSystemUI() {
        // WHY: The About command must route the bundle's marketing version to macOS's panel, not
        // a second hard-coded string, while tests must never present an interactive AppKit panel.
        // The Settings form's forwarding to this action is proven by the hosted About-button test.
        let presenter = CapturingAboutPanelPresenter()
        let action = AboutAction(
            metadata: StaticAboutMetadata(applicationName: "Test Clipboard TTS", applicationVersion: "7.3", build: "abc"),
            presenter: presenter
        )

        action.showAbout()

        XCTAssertEqual(presenter.presentedApplicationName, "Test Clipboard TTS")
        XCTAssertEqual(presenter.presentedApplicationVersion, "7.3")
        XCTAssertEqual(presenter.presentedBuild, "abc")
    }

    func testStandardAboutPanelOptionsNameTheVersionAndTheBuildApart() {
        // WHY: AppKit fills a missing option from the bundle, so a dropped build would show as "(1)".
        let options = StandardAboutPanelPresenter().aboutPanelOptions(
            applicationName: "Test Clipboard TTS", applicationVersion: "7.3", build: "abc"
        )
        XCTAssertEqual(options[.applicationName] as? String, "Test Clipboard TTS")
        XCTAssertEqual(options[.applicationVersion] as? String, "7.3")
        XCTAssertEqual(options[.version] as? String, "abc")
    }

    func testStandardAboutPanelOptionsLinkToBundledLicense() throws {
        // WHY: “LICENSE” in About credits must open the exact resource users receive, rather than
        // leaving them with an unresolvable filename inside the app bundle.
        let expectedLicenseURL = try XCTUnwrap(Bundle.main.url(forResource: "LICENSE", withExtension: nil))
        let options = StandardAboutPanelPresenter().aboutPanelOptions(
            applicationName: "Test Clipboard TTS",
            applicationVersion: "7.3",
            build: "abc"
        )
        let credits = try XCTUnwrap(options[.credits] as? NSAttributedString)
        let licenseRange = (credits.string as NSString).range(of: "LICENSE")

        XCTAssertEqual(credits.attribute(.link, at: licenseRange.location, effectiveRange: nil) as? URL, expectedLicenseURL)
    }
}

/// Covers the Settings control that presents About, which only a hosted form can prove reachable.
///
/// Hosted Settings drives `NSHostingView` and the AppKit controls it builds, so every test here
/// runs on the main actor.
@MainActor
final class SettingsAboutButtonWiringTests: MockURLProtocolTestCase {
    func testSettingsFormExposesAboutButtonThatRoutesToPresenter() {
        // WHY: An injected action alone does not prove users can reach About; the rendered form
        // must keep the conventional control and route its click without opening AppKit UI in tests.
        let secretStore = InMemorySecretStore()
        let audioPlayer = makeOwnedAudioPlayer()
        let defaults = makeOwnedDefaults()
        let networkManager = TestNetworkFactory.makeManager(secretStore: secretStore, defaults: defaults)
        // Opening Settings on OpenAI fetches its model and voice suggestions.
        MockURLProtocol.installRequestHandler { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("{\"data\": []}".utf8))
        }
        let presenter = CapturingAboutPanelPresenter()
        let settings = HostedSettings(
            networkManager: networkManager,
            audioPlayer: audioPlayer,
            secretStore: secretStore,
            defaults: defaults,
            aboutAction: AboutAction(
                metadata: StaticAboutMetadata(applicationName: "Test Clipboard TTS", applicationVersion: "7.3", build: "abc"),
                presenter: presenter
            ),
            testCase: self
        )

        settings.click("About Clipboard TTS")

        XCTAssertEqual(presenter.presentedApplicationName, "Test Clipboard TTS")
        XCTAssertEqual(presenter.presentedApplicationVersion, "7.3")
        settings.release()
    }
}

private struct StaticAboutMetadata: AboutMetadataProviding {
    let applicationName: String
    let applicationVersion: String
    let build: String
}

private struct BundleInfoStub: BundleInfoReading {
    let values: [String: Any]

    func object(forInfoDictionaryKey key: String) -> Any? {
        values[key]
    }
}

private final class CapturingAboutPanelPresenter: AboutPanelPresenting {
    private(set) var presentedApplicationName: String?
    private(set) var presentedApplicationVersion: String?
    private(set) var presentedBuild: String?

    func showAbout(applicationName: String, applicationVersion: String, build: String) {
        presentedApplicationName = applicationName
        presentedApplicationVersion = applicationVersion
        presentedBuild = build
    }
}

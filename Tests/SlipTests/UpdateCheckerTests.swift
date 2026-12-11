import XCTest
@testable import SlipCore

final class UpdateCheckerTests: XCTestCase {
    func testSemanticVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewerVersion("v1.0.1", than: "1.0.0"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("1.2.0", than: "1.1.9"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("2.0.0", than: "1.9.9"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("1.10.0", than: "1.2.0"))
        XCTAssertTrue(UpdateChecker.isNewerVersion("1.0.0", than: "1.0.0-rc.1"))

        XCTAssertFalse(UpdateChecker.isNewerVersion("v1.0.0", than: "1.0.0"))
        XCTAssertFalse(UpdateChecker.isNewerVersion("0.9.9", than: "1.0.0"))
        XCTAssertFalse(UpdateChecker.isNewerVersion("1.0.0-beta.1", than: "1.0.0"))
    }

    func testParseLatestReleasePrefersDmgAndZipAssets() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "name": "Slip 1.2.0",
          "body": "- Added GitHub update checker\\n- Bug fixes",
          "html_url": "https://github.com/shy1118999/slip/releases/tag/v1.2.0",
          "published_at": "2026-12-11T02:00:00Z",
          "assets": [
            {
              "name": "checksums.txt",
              "browser_download_url": "https://github.com/shy1118999/slip/releases/download/v1.2.0/checksums.txt"
            },
            {
              "name": "Slip-1.2.0-macOS.zip",
              "browser_download_url": "https://github.com/shy1118999/slip/releases/download/v1.2.0/Slip-1.2.0-macOS.zip"
            }
          ]
        }
        """

        let release = try UpdateChecker.parseLatestRelease(from: Data(json.utf8))
        XCTAssertEqual(release.tagName, "v1.2.0")
        XCTAssertEqual(release.version, "1.2.0")
        XCTAssertEqual(release.name, "Slip 1.2.0")
        XCTAssertEqual(release.htmlURL.absoluteString, "https://github.com/shy1118999/slip/releases/tag/v1.2.0")
        XCTAssertEqual(
            release.downloadURL?.absoluteString,
            "https://github.com/shy1118999/slip/releases/download/v1.2.0/Slip-1.2.0-macOS.zip"
        )
        XCTAssertTrue(release.notes.contains("Added GitHub update checker"))
    }

    func testParseLatestReleaseWithoutAssetsFallsBackToNilDownloadURL() throws {
        let json = """
        {
          "tag_name": "v1.1.0",
          "name": "",
          "body": null,
          "html_url": "https://github.com/shy1118999/slip/releases/tag/v1.1.0",
          "assets": []
        }
        """

        let release = try UpdateChecker.parseLatestRelease(from: Data(json.utf8))
        XCTAssertEqual(release.version, "1.1.0")
        XCTAssertEqual(release.name, "v1.1.0")
        XCTAssertEqual(release.notes, "")
        XCTAssertNil(release.downloadURL)
    }

    func testAutomaticCheckThrottle() {
        let now: TimeInterval = 1_800_000_000
        XCTAssertFalse(UpdateChecker.shouldPerformAutomaticCheck(autoCheckEnabled: false, lastCheckTimestamp: 0, now: now))
        XCTAssertTrue(UpdateChecker.shouldPerformAutomaticCheck(autoCheckEnabled: true, lastCheckTimestamp: 0, now: now))
        XCTAssertFalse(UpdateChecker.shouldPerformAutomaticCheck(autoCheckEnabled: true, lastCheckTimestamp: now - 3600, now: now))
        XCTAssertTrue(UpdateChecker.shouldPerformAutomaticCheck(autoCheckEnabled: true, lastCheckTimestamp: now - 86_400, now: now))
    }

    func testDefaultRepositoryAndSkipVersionPersistence() {
        let suiteName = "com.slip.tests.update.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SlipSettings(defaults: defaults)
        XCTAssertTrue(settings.autoCheckUpdates)

        let checker = UpdateChecker(settings: settings, currentVersion: "1.0.0")
        XCTAssertEqual(checker.repository, "shy1118999/slip")
        XCTAssertEqual(checker.releasesPageURL.absoluteString, "https://github.com/shy1118999/slip/releases")

        checker.skipVersion("1.1.0")
        XCTAssertEqual(settings.skippedUpdateVersion, "1.1.0")
    }

    func testParseTeamIdentifierFromCodesignOutput() {
        let devIDOutput = """
        Executable=/Applications/Slip.app/Contents/MacOS/Slip
        Identifier=com.opopai.slip
        TeamIdentifier=924LCG43G8
        """
        XCTAssertEqual(UpdateChecker.parseTeamIdentifier(fromCodesignOutput: devIDOutput), "924LCG43G8")

        let adHocOutput = """
        Executable=/tmp/Slip.app/Contents/MacOS/Slip
        TeamIdentifier=not set
        """
        XCTAssertNil(UpdateChecker.parseTeamIdentifier(fromCodesignOutput: adHocOutput))
    }

    func testSwapAndRelaunchScriptEscapesPathsAndHandlesRollback() {
        let script = UpdateChecker.buildSwapAndRelaunchScript(
            pid: 4242,
            newAppPath: "/tmp/slip update/extracted/Slip.app",
            targetAppPath: "/Applications/Slip's App.app",
            stagingDirPath: "/tmp/slip update"
        )
        XCTAssertTrue(script.contains("PID=4242"))
        XCTAssertTrue(script.contains("'/tmp/slip update/extracted/Slip.app'"))
        XCTAssertTrue(script.contains("'/Applications/Slip'\\''s App.app'"))
        XCTAssertTrue(script.contains("open -n '/Applications/Slip'\\''s App.app'"))
        XCTAssertTrue(script.contains(".update-backup"))
    }
}

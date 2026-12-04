import XCTest
@testable import Daylist

@MainActor
final class AppUpdatesTests: XCTestCase {
    private let installer = DaylistRelease.Asset(id: 42, name: "Daylist.dmg", state: "uploaded", size: 1024)
    private let appcast = DaylistRelease.Asset(id: 43, name: "appcast.xml", state: "uploaded", size: 128)

    func testOffersOnlyNewerPublishedInstallers() async throws {
        let installed = try XCTUnwrap(DaylistVersion("0.11.2"))
        let update = try XCTUnwrap(release("v0.11.10").update(after: installed, requiresGitHubAccess: true))
        XCTAssertEqual(update.version.description, "0.11.10")
        XCTAssertEqual(update.feedAsset?.absoluteString, "https://api.github.com/repos/aditya-786/daylist/releases/assets/43")
        XCTAssertTrue(update.requiresGitHubAccess)

        for tag in ["v0.11.1", "v0.11.2", "v0.11.10-beta.1", "v0.11.10/other"] {
            XCTAssertNil(release(tag).update(after: installed, requiresGitHubAccess: false))
        }
        XCTAssertNil(release("v0.11.10", draft: true).update(after: installed, requiresGitHubAccess: false))
        XCTAssertNil(release("v0.11.10", prerelease: true).update(after: installed, requiresGitHubAccess: false))
        XCTAssertNil(release("v0.11.10", assets: [appcast]).update(after: installed, requiresGitHubAccess: false))
        let downloadOnly = try XCTUnwrap(release("v0.11.10", assets: [installer])
            .update(after: installed, requiresGitHubAccess: false))
        XCTAssertNil(downloadOnly.feedAsset)
        XCTAssertEqual(downloadOnly.releaseURL.absoluteString, "https://github.com/aditya-786/daylist/releases/tag/v0.11.10")
    }

    func testDailyChecksCoalesceAndAnOfflineCheckKeepsTheUpdateAvailable() async throws {
        let later = release("v0.11.2")
        var requests = 0
        let updates = AppUpdates(version: "0.11.1") {
            requests += 1
            if requests == 2 { throw URLError(.notConnectedToInternet) }
            return (later, false)
        }
        let start = Date(timeIntervalSince1970: 100)
        updates.checkIfDue(at: start)
        updates.check(at: start)
        try await waitForCheck(updates)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(updates.availableUpdate?.version.description, "0.11.2")

        updates.checkIfDue(at: start.addingTimeInterval(60))
        XCTAssertEqual(updates.state, .checked)
        updates.checkIfDue(at: start.addingTimeInterval(24 * 60 * 60))
        try await waitForCheck(updates)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(updates.availableUpdate?.version.description, "0.11.2")
    }

    private func release(_ tag: String, draft: Bool = false, prerelease: Bool = false,
                         assets: [DaylistRelease.Asset]? = nil) -> DaylistRelease {
        DaylistRelease(tagName: tag, draft: draft, prerelease: prerelease, assets: assets ?? [installer, appcast])
    }

    private func waitForCheck(_ updates: AppUpdates) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while updates.state == .checking {
            guard ContinuousClock.now < deadline else {
                XCTFail("The update check did not finish.")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

import DaylistCore
import XCTest
@testable import Daylist

@MainActor
final class FirstRunTests: XCTestCase {
    func testFirstRunWaitsForSignInAndExplicitSourceSelection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = StateFile(url: folder.appendingPathComponent("state.json"))
        var signedIn = false
        var scans: [[String]] = []
        let app = AppStore(arguments: ["--state", file.url.path, "--no-auto-scan"]) { command, request, _, _, _ in
            switch command {
            case "connections":
                let json = signedIn ? #"{"signedIn":true,"connections":[{"source":"slack","connected":true}]}"#
                                    : #"{"signedIn":false,"connections":[]}"#
                return Data(json.utf8)
            case "sign-in":
                signedIn = true
                return Data(#"{"signedIn":true}"#.utf8)
            case "scan":
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
                scans.append(try XCTUnwrap(payload["sources"] as? [String]))
                return try JSONEncoder().encode(ScanResult(tasks: [], sources: [
                    SourceReport(source: .slack, status: "ok", detail: "Done")
                ], summary: "Done"))
            default:
                XCTFail("Unexpected request \(command)")
                throw CocoaError(.fileReadUnknown)
            }
        }
        XCTAssertTrue(app.needsSetup)
        XCTAssertEqual(app.selectedPage, .connections)
        XCTAssertTrue(app.saved.settings.sources.isEmpty)
        try await waitUntil { app.connectorAccess == .signedOut && !app.isCheckingConnections }
        app.refresh()
        XCTAssertTrue(scans.isEmpty)

        app.signIn()
        try await waitUntil { app.connectorAccess == .ready && !app.isCheckingConnections }
        XCTAssertFalse(app.canFinishSetup)
        app.setSource(.slack, enabled: true)
        XCTAssertTrue(app.canFinishSetup)
        app.finishSetup()
        try await waitUntil { !app.isRefreshing && scans.count == 1 }

        XCTAssertEqual(scans, [["slack"]])
        XCTAssertEqual(app.selectedPage, .today)
        XCTAssertEqual(try file.load().settings.finishedSetup, true)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for Daylist setup.")
                throw CocoaError(.fileReadUnknown)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

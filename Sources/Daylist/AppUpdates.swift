import AppKit
import Combine
import Foundation
import Sparkle

struct DaylistVersion: Comparable, CustomStringConvertible, Sendable {
    private let major: Int
    private let minor: Int
    private let patch: Int

    init?(_ string: String) {
        let version = string.hasPrefix("v") ? string.dropFirst() : string[...]
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

struct DaylistUpdate: Equatable, Sendable {
    let version: DaylistVersion
    let releaseURL: URL
    let installerAsset: URL
    let feedAsset: URL?
    let requiresGitHubAccess: Bool
}

struct DaylistRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let id: Int
        let name: String
        let state: String
        let size: Int

        var isUploaded: Bool { id > 0 && state == "uploaded" && size > 0 }
    }

    let tagName: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets
    }

    func update(after installedVersion: DaylistVersion, requiresGitHubAccess: Bool) -> DaylistUpdate? {
        guard !draft, !prerelease, let version = DaylistVersion(tagName), version > installedVersion,
              let installer = assets.first(where: { $0.name == "Daylist.dmg" && $0.isUploaded }) else { return nil }
        let feed = assets.first { $0.name == "appcast.xml" && $0.isUploaded }
        return DaylistUpdate(
            version: version,
            releaseURL: DaylistReleases.page.appendingPathComponent("tag").appendingPathComponent(tagName),
            installerAsset: DaylistReleases.assetURL(installer.id),
            feedAsset: feed.map { DaylistReleases.assetURL($0.id) },
            requiresGitHubAccess: requiresGitHubAccess
        )
    }
}

enum DaylistReleases {
    static let repository = "aditya-786/daylist"
    static let page = URL(string: "https://github.com/\(repository)/releases")!
    static let api = URL(string: "https://api.github.com/repos/\(repository)/releases")!
    private static let latestPath = "repos/\(repository)/releases/latest"

    enum LookupError: Error { case repositoryAccess, unavailable }

    static func assetURL(_ id: Int) -> URL {
        api.appendingPathComponent("assets").appendingPathComponent(String(id))
    }

    static func latest() async throws -> (DaylistRelease, Bool) {
        var request = URLRequest(url: api.appendingPathComponent("latest"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Daylist", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            return (try JSONDecoder().decode(DaylistRelease.self, from: data), false)
        case 404:
            // GitHub returns 404 for private releases without repository access.
            let data = try await github(["api", "--hostname", "github.com", "--method", "GET", latestPath])
            return (try JSONDecoder().decode(DaylistRelease.self, from: data), true)
        default:
            throw LookupError.unavailable
        }
    }

    static func authorization() async throws -> String {
        let data = try await github(["auth", "token", "--hostname", "github.com"])
        guard let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw LookupError.repositoryAccess
        }
        return "Bearer \(token)"
    }

    static func privateFeedURL(asset: URL, authorization: String) async throws -> URL {
        // Sparkle requests RSS for feeds. GitHub's private asset API needs a
        // media request first to obtain the temporary GitHub download URL.
        let session = URLSession(configuration: .ephemeral, delegate: StopAtRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: asset, timeoutInterval: 12)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location),
              url.scheme == "https", ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host),
              url.user == nil, url.password == nil, url.port == nil else { throw LookupError.repositoryAccess }
        return url
    }

    private final class StopAtRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func github(_ arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh",
                                      home.appendingPathComponent(".local/bin/gh").path]
                    guard let executable = candidates.first(where: CodexExecutable.isExecutable(at:)) else {
                        throw LookupError.repositoryAccess
                    }
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    var environment = ProcessInfo.processInfo.environment
                    environment["GH_PROMPT_DISABLED"] = "1"
                    environment["GH_NO_UPDATE_NOTIFIER"] = "1"
                    process.environment = environment
                    let output = Pipe()
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    process.standardInput = FileHandle.nullDevice
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeout)
                    defer { timeout.cancel() }
                    let data = try output.fileHandleForReading.readToEnd() ?? Data()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else { throw LookupError.repositoryAccess }
                    return data
                })
            }
        }
    }
}

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    enum CheckState: Equatable { case idle, checking, checked, failed(String) }

    @Published private(set) var state: CheckState = .idle
    @Published private(set) var availableUpdate: DaylistUpdate?
    @Published private(set) var installing = false
    let installedVersion: DaylistVersion?

    private let latestRelease: () async throws -> (DaylistRelease, Bool)
    private var nextCheck = Date.distantPast
    private lazy var installer = SPUStandardUpdaterController(startingUpdater: false,
                                                               updaterDelegate: self, userDriverDelegate: nil)
    private var installerStarted = false
    private var installerFeed: URL?
    private var installerAsset: URL?
    private var installerAuthorization: String?

    init(version: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         latestRelease: @escaping () async throws -> (DaylistRelease, Bool) = DaylistReleases.latest) {
        installedVersion = version.flatMap(DaylistVersion.init)
        self.latestRelease = latestRelease
        super.init()
    }

    func checkIfDue(at now: Date = .now) {
        guard installedVersion != nil, now >= nextCheck else { return }
        check(at: now)
    }

    func check(at now: Date = .now) {
        guard state != .checking else { return }
        guard let installedVersion else {
            state = .failed("Run the packaged Daylist app to check for updates.")
            return
        }
        state = .checking
        nextCheck = now.addingTimeInterval(24 * 60 * 60)
        Task { [weak self, latestRelease] in
            do {
                let (release, requiresGitHubAccess) = try await latestRelease()
                self?.availableUpdate = release.update(after: installedVersion, requiresGitHubAccess: requiresGitHubAccess)
                self?.state = .checked
            } catch DaylistReleases.LookupError.repositoryAccess {
                self?.state = .failed("Sign in with GitHub CLI for private update checks, or view releases on GitHub.")
            } catch {
                self?.state = .failed("Couldn’t check for updates. Try again later.")
                self?.nextCheck = now.addingTimeInterval(60 * 60)
            }
        }
    }

    func installUpdate() {
        guard let update = availableUpdate, !installing else { return }
        guard let feedAsset = update.feedAsset else {
            NSWorkspace.shared.open(update.releaseURL)
            return
        }
        installing = true
        Task { [weak self] in
            do {
                let authorization = update.requiresGitHubAccess ? try await DaylistReleases.authorization() : nil
                let feed: URL
                if let authorization {
                    feed = try await DaylistReleases.privateFeedURL(asset: feedAsset, authorization: authorization)
                } else {
                    feed = DaylistReleases.page.appendingPathComponent("download")
                        .appendingPathComponent(update.releaseURL.lastPathComponent).appendingPathComponent("appcast.xml")
                }
                self?.startInstaller(feed: feed, asset: update.installerAsset, authorization: authorization)
            } catch {
                self?.installing = false
                self?.state = .failed("GitHub access is needed to install this update. You can download it from Releases.")
            }
        }
    }

    private func startInstaller(feed: URL, asset: URL, authorization: String?) {
        installerFeed = feed
        installerAsset = asset
        installerAuthorization = authorization
        if !installerStarted {
            installer.startUpdater()
            installerStarted = true
        }
        guard installer.updater.canCheckForUpdates else {
            installerAuthorization = nil
            installing = false
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        installer.checkForUpdates(nil)
    }

    func feedURLString(for updater: SPUUpdater) -> String? { installerFeed?.absoluteString }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // Apply authentication to the verified release asset only, never to the feed or release notes.
        guard request.url == installerAsset else { request.url = nil; return }
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(installerAuthorization, forHTTPHeaderField: "Authorization")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        installerAuthorization = nil
        installing = false
    }
}

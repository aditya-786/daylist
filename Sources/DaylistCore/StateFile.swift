import Foundation
import Darwin

public struct StateFile: Sendable {
    public struct StagedWrite: Sendable {
        fileprivate let temporary: URL
        fileprivate let destination: URL

        public func commit() throws {
            guard Darwin.rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        public func discard() {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> SavedState {
        guard FileManager.default.fileExists(atPath: url.path) else { return SavedState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var value = try decoder.decode(SavedState.self, from: Data(contentsOf: url))
        guard value.version == 1 else { throw CocoaError(.fileReadUnknown) }
        for index in value.tasks.indices where value.tasks[index].productionReview == nil {
            value.tasks[index].recognizeProductionReview()
        }
        value.settings.scanHour = min(23, max(0, value.settings.scanHour))
        value.settings.scanMinute = min(59, max(0, value.settings.scanMinute))
        if let interval = value.settings.refreshInterval, interval.amount < 1 {
            value.settings.refreshInterval = nil
        }
        value.settings.connectionRefreshIntervals = value.settings.connectionRefreshIntervals?.filter {
            TaskSource(rawValue: $0.key) != nil && $0.value.amount > 0
        }
        value.settings.lookbackDays = min(30, max(1, value.settings.lookbackDays))
        if value.settings.messageMonitoring == nil { value.settings.messageMonitoring = value.settings.automatic }
        value.pruneUnselectedSources(at: Date())
        return value
    }

    public func save(_ state: SavedState) throws {
        let staged = try stage(state)
        do { try staged.commit() }
        catch { staged.discard(); throw error }
    }

    public func stage(_ state: SavedState) throws -> StagedWrite {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        // Prepare a private sibling so the final rename can publish the complete snapshot atomically.
        let temporary = directory.appendingPathComponent(".daylist-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        return StagedWrite(temporary: temporary, destination: url)
    }
}

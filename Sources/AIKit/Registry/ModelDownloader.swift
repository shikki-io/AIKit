import CoreKit
import Foundation
import Logging

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Progress information for an ongoing download.
struct DownloadProgress: Sendable {
    let bytesDownloaded: Int64
    let totalBytes: Int64?

    init(bytesDownloaded: Int64, totalBytes: Int64?) {
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
    }

    /// Fraction complete (0.0 to 1.0), or 0 if total is unknown.
    var fraction: Double {
        guard let total = totalBytes, total > 0 else { return 0.0 }
        return Double(bytesDownloaded) / Double(total)
    }

    /// Human-readable size string, e.g. "4.23 GB".
    var formattedSize: String {
        Self.formatBytes(bytesDownloaded)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(bytes)
        var unitIndex = 0
        while size >= 1024 && unitIndex < units.count - 1 {
            size /= 1024
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(bytes) B"
        }
        return String(format: "%.2f %@", size, units[unitIndex])
    }
}

/// Where a partial transfer's resume token is kept: beside the file it belongs to.
struct DownloadResumeStore: Sendable {

    /// The extension appended to a destination's name.
    static let tokenExtension = "aikit-resume"

    private var fileManager: FileManager { .default }

    /// Where the token for `destination` lives.
    func location(for destination: URL) -> URL {
        destination.appendingPathExtension(Self.tokenExtension)
    }

    /// The stored token, or `nil` when there is none to resume from.
    func token(for destination: URL) throws -> Data? {
        do {
            let data = try Data(contentsOf: location(for: destination))
            return data.isEmpty ? nil : data
        } catch where FileManager.isAbsence(error) {
            return nil
        }
    }

    /// Keep `token` so the next attempt can continue.
    func save(_ token: Data, for destination: URL) throws {
        let url = location(for: destination)
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try token.write(to: url, options: .atomic)
    }

    /// Forget any token for `destination`.
    func clear(for destination: URL) {
        fileManager.discardLeftover(at: location(for: destination))
    }
}

/// Async model downloader with progress reporting and resume.
struct ModelDownloader: Sendable {

    /// How bytes actually move.
    typealias Transport = @Sendable (
        _ url: URL,
        _ destination: URL,
        _ resumeToken: Data?,
        _ onProgress: @Sendable @escaping (DownloadProgress) -> Void
    ) async throws -> Void

    private let transport: Transport
    private let resume: DownloadResumeStore

    /// - Parameters:
    init(transport: Transport? = nil, resume: DownloadResumeStore = DownloadResumeStore()) {
        self.transport = transport ?? { url, destination, token, onProgress in
            try await Self.urlSessionTransfer(
                from: url, to: destination, resumeToken: token, onProgress: onProgress)
        }
        self.resume = resume
    }

    /// Download a file from URL to the resolved location, with progress.
    ///
    /// `@concurrent` (BR-62-03): this is where the bytes actually move —
    /// `FileManager` work and a transfer that can run for minutes.
    @concurrent
    func download(
        from url: URL,
        to destination: ModelFileDestination,
        onProgress: @Sendable @escaping (DownloadProgress) -> Void
    ) async throws {
        let target = destination.url
        let parentDir = target.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentDir.path) {
            try FileManager.default.createDirectory(
                at: parentDir,
                withIntermediateDirectories: true
            )
        }

        guard let token = try resume.token(for: target) else {
            try await attempt(url, target, nil, onProgress)
            resume.clear(for: target)
            return
        }

        do {
            try await attempt(url, target, token, onProgress)
        } catch {
            try Task.checkCancellation()
            resume.clear(for: target)
            try await attempt(url, target, nil, onProgress)
        }
        resume.clear(for: target)
    }

    /// One transfer, keeping whatever resume token its failure carried.
    private func attempt(
        _ url: URL,
        _ target: URL,
        _ token: Data?,
        _ onProgress: @Sendable @escaping (DownloadProgress) -> Void
    ) async throws {
        do {
            try await transport(url, target, token, onProgress)
        } catch {
            if let fresh = Self.resumeToken(from: error) {
                keep(fresh, for: target)
            }
            throw error
        }
    }

    /// Keeps a failed transfer's token. Not saving it is logged: the transfer's own error is the one to raise.
    private func keep(_ token: Data, for target: URL) {
        do {
            try resume.save(token, for: target)
        } catch {
            Logger(label: "aikit.model-download").warning("The resume token for \(target.path) was not kept: \(error)")
        }
    }

    /// The resume token a failed download carries, if any. Linux's Foundation provides none.
    static func resumeToken(from error: any Error) -> Data? {
        #if canImport(FoundationNetworking)
            return nil
        #else
            return (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        #endif
    }

    /// The production transfer: one `URLSession` download, resumed when a token
    /// was given.
    private static func urlSessionTransfer(
        from url: URL,
        to destination: URL,
        resumeToken: Data?,
        onProgress: @Sendable @escaping (DownloadProgress) -> Void
    ) async throws {
        let delegate = DownloadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)

        defer { session.invalidateAndCancel() }

        let tempURL: URL
        let response: URLResponse
        #if canImport(FoundationNetworking)
            (tempURL, response) = try await session.download(from: url)
        #else
            if let resumeToken {
                (tempURL, response) = try await session.download(resumeFrom: resumeToken)
            } else {
                (tempURL, response) = try await session.download(from: url)
            }
        #endif

        guard let httpResponse = response as? HTTPURLResponse,
            200..<400 ~= httpResponse.statusCode
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw AIKitError.downloadFailed("HTTP \(statusCode)")
        }

        // Move temp file to destination
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
    }
}

// MARK: - URLSession Delegate

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let onProgress: @Sendable (DownloadProgress) -> Void

    init(onProgress: @Sendable @escaping (DownloadProgress) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Handled by the caller via the async download(from:) return value.
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let progress = DownloadProgress(bytesDownloaded: totalBytesWritten, totalBytes: total)
        onProgress(progress)
    }
}

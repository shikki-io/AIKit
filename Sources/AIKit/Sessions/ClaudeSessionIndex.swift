import CoreKit
import Foundation

// MARK: - AgentSessionEntry

// MARK: - AgentSessionEntry

/// One resumable claude-code session on disk.
public struct AgentSessionEntry: Equatable, Sendable {
    /// The claude session UUID (parsed from the .jsonl file's basename).
    public let sessionID: String

    /// Absolute path to the .jsonl transcript file.
    public let jsonlPath: String

    /// The slug directory name under `~/.claude/projects/`
    /// (e.g. `-Users-alex-code-myproject`).
    public let projectSlug: String

    /// Best-effort resolved cwd.
    public let cwd: String?

    /// File modification time.
    public let mtime: Date

    /// Total .jsonl size in bytes.
    public let sizeBytes: Int64

    /// First user-message snippet (~120 chars, whitespace-collapsed).
    /// `nil` when the file has no user-message or is unreadable.
    public let firstMessageTopic: String?

    public init(
        sessionID: String,
        jsonlPath: String,
        projectSlug: String,
        cwd: String?,
        mtime: Date,
        sizeBytes: Int64,
        firstMessageTopic: String?
    ) {
        self.sessionID = sessionID
        self.jsonlPath = jsonlPath
        self.projectSlug = projectSlug
        self.cwd = cwd
        self.mtime = mtime
        self.sizeBytes = sizeBytes
        self.firstMessageTopic = firstMessageTopic
    }

    /// Age in seconds relative to `now` (default: current wall clock).
    public func ageSeconds(now: Date = Date()) -> TimeInterval {
        max(0, now.timeIntervalSince(mtime))
    }

    /// Compact age label (`"5s"`, `"2m"`, `"2h"`, `"3d"`).
    public func ageString(now: Date = Date()) -> String {
        let s = Int(ageSeconds(now: now))
        if s < 60 { return "\(s)s" }
        if s < 3_600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3_600)h" }
        return "\(s / 86_400)d"
    }

    /// Fine-grained byte label (`"812 B"`, `"4.7 KB"`, `"1.2 MB"`, `"2.10 GB"`).
    public var sizeString: String {
        let kb = Double(sizeBytes) / 1_024
        if kb < 1 { return "\(sizeBytes) B" }
        if kb < 1_024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1_024
        if mb < 1_024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1_024)
    }
}

// MARK: - ClaudeSessionIndex

/// Filesystem scanner over `~/.claude/projects/<slug>/<uuid>.jsonl` transcripts.
public enum ClaudeSessionIndex {
    /// Default projects root (`~/.claude/projects`).
    public static var defaultRoot: String {
        ToolLocation.claudeProjects.url().path(percentEncoded: false)
    }

    // MARK: - Scan

    /// Scan every .jsonl transcript under `root` and return entries sorted newest-first.
    ///
    /// - Parameters:
    ///   - root: Projects root. Defaults to ``defaultRoot``.
    ///   - maxAge: When non-nil, entries older than `maxAge` seconds are dropped.
    ///   - limit: When non-nil, at most `limit` entries are returned, after sorting.
    ///   - now: Injectable clock for `maxAge` filtering.
    /// - Returns: Entries sorted by mtime descending, newest first.
    /// - Throws: Any error the filesystem raises other than the root being absent,
    ///   which yields an empty array.
    public static func scan(
        root: String? = nil,
        maxAge: TimeInterval? = nil,
        limit: Int? = nil,
        now: Date = Date()
    ) throws -> [AgentSessionEntry] {
        let rootPath = root ?? defaultRoot
        let fm = FileManager.default

        let projectDirs: [String]
        do {
            projectDirs = try fm.contentsOfDirectory(atPath: rootPath)
        } catch where FileManager.isAbsence(error) {
            return []
        }

        var results: [AgentSessionEntry] = []
        for slug in projectDirs {
            let dir = joinPath(rootPath, slug)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
            let files = try fm.contentsOfDirectory(atPath: dir)
            for file in files where file.hasSuffix(".jsonl") {
                let path = joinPath(dir, file)
                guard let entry = try makeEntry(jsonlPath: path, projectSlug: slug) else { continue }
                if let maxAge, entry.ageSeconds(now: now) > maxAge { continue }
                results.append(entry)
            }
        }

        results.sort { $0.mtime > $1.mtime }
        if let limit, limit >= 0, results.count > limit {
            results = Array(results.prefix(limit))
        }
        return results
    }

    // MARK: - Entry construction

    /// Build one `AgentSessionEntry` from a jsonl transcript path.
    /// Returns nil when the file is gone or has no valid basename.
    public static func makeEntry(jsonlPath: String, projectSlug: String) throws -> AgentSessionEntry? {
        let fm = FileManager.default
        guard let attrs = try fm.attributesIfPresent(atPath: jsonlPath) else { return nil }
        let mtime = (attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        let basename = URL(filePath: jsonlPath).lastPathComponent
        guard basename.hasSuffix(".jsonl") else { return nil }
        let sessionID = String(basename.dropLast(".jsonl".count))
        guard !sessionID.isEmpty else { return nil }

        let (cwd, topic) = probeHeader(path: jsonlPath, maxBytes: 64 * 1_024)
        let resolvedCwd = cwd ?? decodeSlug(projectSlug)

        return AgentSessionEntry(
            sessionID: sessionID,
            jsonlPath: jsonlPath,
            projectSlug: projectSlug,
            cwd: resolvedCwd,
            mtime: mtime,
            sizeBytes: size,
            firstMessageTopic: topic
        )
    }

    // MARK: - Slug decoding

    /// Best-effort decode of a claude project slug back into an absolute path.
    ///
    /// The slug replaces every path separator with `-`, so the mapping is lossy: a
    /// dash inside a segment is indistinguishable from a separator. The walk starts
    /// at the filesystem root and consumes as many trailing dashes as still match a
    /// real directory.
    ///
    /// - Parameters:
    ///   - slug: The project slug, which must begin with `-`.
    ///   - fileManager: The filesystem the walk probes.
    /// - Returns: The decoded absolute path, or nil when no candidate matches an
    ///   existing directory — the caller falls back to the raw slug or the cwd
    ///   recorded inside the transcript.
    public static func decodeSlug(
        _ slug: String,
        fileManager: FileManager = .default
    ) -> String? {
        guard slug.hasPrefix("-") else { return nil }
        let stripped = String(slug.dropFirst())
        guard !stripped.isEmpty else { return RoutePath.separator }

        let tokens = stripped.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        return walk(tokens: tokens, index: 0, prefix: RoutePath.separator, fileManager: fileManager)
    }

    private static func walk(
        tokens: [String],
        index: Int,
        prefix: String,
        fileManager: FileManager
    ) -> String? {
        if index >= tokens.count { return prefix }

        var dotPrefix = ""
        var idx = index
        while idx < tokens.count, tokens[idx].isEmpty {
            dotPrefix += "."
            idx += 1
        }
        if idx >= tokens.count {
            return nil
        }

        var end = tokens.count
        while end > idx {
            let segment = dotPrefix + tokens[idx..<end].joined(separator: "-")
            let candidate = joinPath(prefix, segment)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue,
                let deeper = walk(
                    tokens: tokens,
                    index: end,
                    prefix: candidate,
                    fileManager: fileManager
                ) {
                return deeper
            }
            end -= 1
        }
        return nil
    }

    private static func joinPath(_ directory: String, _ name: String) -> String {
        URL(fileURLWithPath: directory, isDirectory: true).appending(path: name, directoryHint: .notDirectory).path
    }

    // MARK: - Header probe

    /// Read the first `maxBytes` of the jsonl and extract `(cwd, firstUserTopic)`.
    static func probeHeader(path: String, maxBytes: Int) -> (cwd: String?, topic: String?) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return (nil, nil) }
        defer { try? fh.close() }

        let data = fh.readData(ofLength: maxBytes)
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return (nil, nil)
        }

        var cwd: String?
        var topic: String?

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let str = String(line)
            if cwd == nil, let extracted = extractStringField(json: str, key: "cwd") {
                cwd = extracted
            }
            if topic == nil, str.contains("\"type\":\"user\""),
                let content = extractStringField(json: str, key: "content") {
                topic = shortenTopic(content)
            }
            if cwd != nil, topic != nil { break }
        }

        return (cwd, topic)
    }

    /// The character a JSON `\`-escape stands for.
    private static func unescaped(_ escape: Character) -> Character {
        switch escape {
        case "n": "\n"
        case "t": "\t"
        case "r": "\r"
        default: escape
        }
    }

    /// Extract `"<key>":"<value>"` from a JSON line, handling standard escapes.
    /// Returns nil when the key is absent or the value is not a string.
    static func extractStringField(json: String, key: String) -> String? {
        let needle = "\"\(key)\":\""
        guard let range = json.range(of: needle) else { return nil }
        var iter = range.upperBound
        var result = ""
        while iter < json.endIndex {
            let ch = json[iter]
            if ch == "\\" {
                let next = json.index(after: iter)
                guard next < json.endIndex else { break }
                result.append(unescaped(json[next]))
                iter = json.index(after: next)
            } else if ch == "\"" {
                return result
            } else {
                result.append(ch)
                iter = json.index(after: iter)
            }
        }
        return nil
    }

    /// Collapse whitespace and clip to ~120 chars for the picker preview.
    static func shortenTopic(_ raw: String, limit: Int = 120) -> String {
        let collapsed =
            raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }
}

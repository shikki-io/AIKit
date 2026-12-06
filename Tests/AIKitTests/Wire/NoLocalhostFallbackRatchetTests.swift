import CoreKit
import CoreKitTestSupport
import Foundation
import Testing

@testable import AIKit

@Suite("No localhost fallback, and no route literal, anywhere in Sources")
struct NoLocalhostFallbackRatchetTests {

    /// The string literals on the right-hand side of a `??` in `text`.
    static func fallbackLiterals(in text: some StringProtocol) -> [String] {
        String(text).matches(of: #/\?\?\s*"(?<literal>[^"\n]*)"/#).map { String($0.output.literal) }
    }

    /// Whether a `??` literal names a host, which is what makes the fallback
    /// one of BR-AIL-18's.
    static func namesAHost(_ literal: String) -> Bool {
        let lowered = literal.lowercased()
        return forbiddenHosts.contains { lowered.contains($0) }
    }

    /// The host words that make such a fallback a localhost fallback.
    static let forbiddenHosts = ["http", "https", "localhost", "127.0.0.1", "0.0.0.0", "::1"]

    /// Route prefixes that belong to an endpoint enum and nowhere else
    /// (BR-AIL-09, BR-AIL-16).
    static let routeLiterals = ["\"/v1", "\"/api/v1"]

    @Test("no ?? falls back to a host literal in Sources")
    func noLocalhostFallback() throws {
        var offenders: [String] = []

        for file in try Self.swiftFiles(under: Self.sourcesRoot) {
            let code = Self.codeOnly(try String(contentsOf: file, encoding: .utf8))
            for (offset, line) in code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                for literal in Self.fallbackLiterals(in: line) where Self.namesAHost(literal) {
                    offenders.append("\(Self.relative(file)):\(offset + 1) — ?? \"\(literal)\"")
                }
            }
        }

        #expect(
            offenders.isEmpty,
            """
            BR-AIL-18: an absent or unparseable address is an error naming the \
            value, never a request to the local machine. Offending fallbacks: \
            \(offenders.joined(separator: " | "))
            """
        )
    }

    @Test("no route literal is written outside Sources/AIKit/Engines/Endpoints")
    func noRouteLiteralOutsideEndpoints() throws {
        var offenders: [String] = []

        for file in try Self.swiftFiles(under: Self.sourcesRoot) {
            guard !file.path.contains("/Endpoints/") else { continue }
            let code = Self.codeOnly(try String(contentsOf: file, encoding: .utf8))
            let hits = Self.routeLiterals.filter { code.contains($0) }
            guard !hits.isEmpty else { continue }
            offenders.append("\(Self.relative(file)) — \(hits.joined(separator: ", "))")
        }

        #expect(offenders.isEmpty, "route literals outside an Endpoints directory: \(offenders)")
    }

    @Test("the forbidden shapes are still recognised, so a pass means a clean tree")
    func theRatchetStillCatchesWhatItIsFor() throws {
        let deleted = [
            #"self.baseURL = baseURL ?? env["LMSTUDIO_URL"] ?? "http://127.0.0.1:1234""#,
            #"ProcessInfo.processInfo.environment["MLX_LM_BASE_URL"] ?? "http://localhost:8080""#,
            #"let scheme = URLComponents(string: raw)?.scheme ?? "http""#,
            #"let host = URLComponents(string: raw)?.host ?? "127.0.0.1""#,
        ]

        for line in deleted {
            #expect(
                Self.fallbackLiterals(in: line).contains(where: Self.namesAHost),
                "the fallback rule no longer recognises: \(line)"
            )
        }

        let allowed = [
            #"self.model = model ?? "local-model""#,
            #"public static func lmStudio(baseURL: String = "http://127.0.0.1:1234")"#,
        ]
        for line in allowed {
            #expect(
                !Self.fallbackLiterals(in: line).contains(where: Self.namesAHost),
                "the fallback rule flags something it should not: \(line)"
            )
        }

        #expect(Self.codeOnly(#"let a = x // "http://127.0.0.1" in a comment"#).contains("//") == false)
        #expect(Self.codeOnly(#"let a = y ?? "http://127.0.0.1""#).contains("127.0.0.1"))
    }

    @Test("the scan actually read the Sources tree")
    func theScanFoundFiles() throws {
        let files = try Self.swiftFiles(under: Self.sourcesRoot)
        #expect(files.count >= 50, "only \(files.count) Swift files found under \(Self.sourcesRoot.path)")
        #expect(files.contains { $0.lastPathComponent == "AIServerAddress.swift" })
    }

    /// `Sources/`, found from this file rather than from the process's working
    /// directory, which a test runner does not promise.
    static var sourcesRoot: URL {
        TestPackagePaths.packageRoot()
            .appending(path: "Sources")
    }

    static func relative(_ file: URL) -> String {
        let root = sourcesRoot.deletingLastPathComponent().path
        return file.path.hasPrefix(root)
            ? String(file.path.dropFirst(root.count + 1))
            : file.path
    }

    static func swiftFiles(under directory: URL) throws -> [URL] {
        guard
            let walker = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// `source` with every comment replaced by spaces and every newline kept, so a match's line number is still the
    /// file's line number.
    static func codeOnly(_ source: String) -> String {
        var scanner = CommentStripper(source: source)
        return scanner.run()
    }

    /// One string literal found in a file: its VALUE, and the line it opened
    /// on.
    struct Hit: Sendable, Equatable {
        /// The literal's value — escapes resolved, so `"{\"a\":1}"` reads as
        /// `{"a":1}` and can be handed to a JSON parser.
        let text: String
        /// 1-indexed, and the line of the OPENING delimiter, so a multiline
        /// literal is reported where a reader will look for it.
        let line: Int
    }

    /// Every string literal in `code`, in all three Swift spellings.
    static func stringLiterals(in code: String) -> [Hit] {
        var scanner = StringLiteralScanner(source: code)
        return scanner.run()
    }

    /// `Tests/`, found from this file rather than from the working directory.
    static var testsRoot: URL {
        TestPackagePaths.packageRoot()
            .appending(path: "Tests")
    }

    /// The repo root — the parent of `Sources/` and `Tests/`.
    static var repoRoot: URL { testsRoot.deletingLastPathComponent() }

    /// `file` as a repo-relative path, which is how a declaration names it and
    /// how a failure message should read.
    static func relativeToRepo(_ file: URL) -> String {
        let root = repoRoot.path
        return file.path.hasPrefix(root)
            ? String(file.path.dropFirst(root.count + 1))
            : file.path
    }
}

/// Pulls the string literals out of Swift source, resolving escapes.
private struct StringLiteralScanner {
    private static let slash = Character(PathSeparator.posix.rawValue)

    let characters: [Character]
    var index = 0
    var line = 1
    var hits: [NoLocalhostFallbackRatchetTests.Hit] = []

    init(source: String) {
        characters = Array(source)
    }

    mutating func run() -> [NoLocalhostFallbackRatchetTests.Hit] {
        while index < characters.count {
            if characters[index] == "\n" {
                line += 1
                index += 1
            } else if let hashes = rawOpener() {
                readRaw(hashes: hashes)
            } else if matches("\"\"\"") {
                readDelimited(open: 3, terminator: "\"\"\"", raw: false, stopsAtNewline: false)
            } else if characters[index] == "\"" {
                readDelimited(open: 1, terminator: "\"", raw: false, stopsAtNewline: true)
            } else {
                index += 1
            }
        }
        return hits
    }

    private func peek(_ offset: Int) -> Character? {
        let target = index + offset
        return target < characters.count ? characters[target] : nil
    }

    private func matches(_ text: String) -> Bool {
        text.enumerated().allSatisfy { peek($0.offset) == $0.element }
    }

    /// The number of `#` opening a raw literal here, or nil.
    private func rawOpener() -> Int? {
        guard characters[index] == "#" else { return nil }
        var hashes = 0
        while peek(hashes) == "#" { hashes += 1 }
        return peek(hashes) == "\"" ? hashes : nil
    }

    private mutating func readRaw(hashes: Int) {
        let closing = "\"" + String(repeating: "#", count: hashes)
        let opensMultiline = (0..<3).allSatisfy { peek(hashes + $0) == "\"" }
        index += hashes + (opensMultiline ? 3 : 1)
        readBody(terminator: closing, raw: true, stopsAtNewline: false)
    }

    private mutating func readDelimited(open: Int, terminator: String, raw: Bool, stopsAtNewline: Bool) {
        index += open
        readBody(terminator: terminator, raw: raw, stopsAtNewline: stopsAtNewline)
    }

    private mutating func readBody(terminator: String, raw: Bool, stopsAtNewline: Bool) {
        let startLine = line
        var body = ""
        while index < characters.count {
            if matches(terminator) {
                index += terminator.count
                hits.append(.init(text: body, line: startLine))
                return
            }
            let character = characters[index]
            if character == "\n" {
                if stopsAtNewline {
                    return
                }
                line += 1
                body.append(character)
                index += 1
            } else if !raw, character == "\\" {
                body += escape()
            } else {
                body.append(character)
                index += 1
            }
        }
    }

    /// Resolves one backslash escape, including an interpolation.
    private mutating func escape() -> String {
        guard let next = peek(1) else {
            index += 1
            return "\\"
        }
        if next == "(" {
            skipInterpolation()
            return "INTERP"
        }
        index += 2
        switch next {
        case "\"": return "\""
        case "\\": return "\\"
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case Self.slash: return String(Self.slash)
        default: return "\\" + String(next)
        }
    }

    /// Steps over `\( … )`, counting nested parentheses.
    private mutating func skipInterpolation() {
        index += 2
        var depth = 1
        while index < characters.count, depth > 0 {
            switch characters[index] {
            case "(": depth += 1
            case ")": depth -= 1
            case "\n": line += 1
            default: break
            }
            index += 1
        }
    }
}

/// The little state machine `codeOnly` runs.
private struct CommentStripper {
    private static let slash = Character(PathSeparator.posix.rawValue)

    enum State { case code, lineComment, blockComment, string, multilineString, rawString }

    let characters: [Character]
    var index = 0
    var state: State = .code
    var blockDepth = 0
    /// How many `#` opened the raw literal being scanned, so `"` + that many closes it. W24: `Tests/` is full of
    /// `#"…"#`, and without this state a `//` inside one was read as a comment and the rest of the line vanished.
    var rawHashes = 0
    var output = ""

    init(source: String) {
        characters = Array(source)
        output.reserveCapacity(source.count)
    }

    mutating func run() -> String {
        while index < characters.count {
            switch state {
            case .code: stepCode()
            case .lineComment: stepLineComment()
            case .blockComment: stepBlockComment()
            case .string: stepString()
            case .multilineString: stepMultilineString()
            case .rawString: stepRawString()
            }
        }
        return output
    }

    private func peek(_ offset: Int) -> Character? {
        let target = index + offset
        return target < characters.count ? characters[target] : nil
    }

    private var current: Character { characters[index] }

    private mutating func take(_ count: Int, as replacement: String) {
        output += replacement
        index += count
    }

    private mutating func stepCode() {
        if current == "#", let hashes = rawLiteralOpener() {
            state = .rawString
            rawHashes = hashes
            take(hashes + 1, as: String(repeating: "#", count: hashes) + "\"")
        } else if current == Self.slash, peek(1) == Self.slash {
            state = .lineComment
            take(2, as: "  ")
        } else if current == Self.slash, peek(1) == "*" {
            state = .blockComment
            blockDepth = 1
            take(2, as: "  ")
        } else if current == "\"", peek(1) == "\"", peek(2) == "\"" {
            state = .multilineString
            take(3, as: "\"\"\"")
        } else {
            if current == "\"" { state = .string }
            take(1, as: String(current))
        }
    }

    private mutating func stepLineComment() {
        if current == "\n" {
            state = .code
            take(1, as: "\n")
        } else {
            take(1, as: " ")
        }
    }

    private mutating func stepBlockComment() {
        if current == Self.slash, peek(1) == "*" {
            blockDepth += 1
            take(2, as: "  ")
        } else if current == "*", peek(1) == Self.slash {
            blockDepth -= 1
            take(2, as: "  ")
            if blockDepth == 0 { state = .code }
        } else {
            take(1, as: current == "\n" ? "\n" : " ")
        }
    }

    private mutating func stepString() {
        if current == "\\", let next = peek(1) {
            take(2, as: "\\\(next)")
            return
        }
        if current == "\"" || current == "\n" { state = .code }
        take(1, as: String(current))
    }

    private mutating func stepMultilineString() {
        if current == "\"", peek(1) == "\"", peek(2) == "\"" {
            state = .code
            take(3, as: "\"\"\"")
        } else {
            take(1, as: String(current))
        }
    }

    /// The number of `#` opening a raw literal here, or nil if this `#` starts
    /// something else (`#expect`, `#filePath`, `#if`).
    private func rawLiteralOpener() -> Int? {
        var hashes = 0
        while peek(hashes) == "#" { hashes += 1 }
        return peek(hashes) == "\"" ? hashes : nil
    }

    /// Inside `#"…"#`. Nothing escapes in a raw literal, so the only thing to look for is `"` followed by the same
    /// number of `#` that opened it. That also terminates `#"""…"""#` correctly, at the last of the three quotes.
    private mutating func stepRawString() {
        if current == "\"", (1...rawHashes).allSatisfy({ peek($0) == "#" }) {
            state = .code
            take(rawHashes + 1, as: "\"" + String(repeating: "#", count: rawHashes))
        } else {
            take(1, as: String(current))
        }
    }
}

/// W24, carried from W21 (AIKit#18 r4500587739): *"I see too many `http://127.0.0.1:1234` in all the tests we did not
/// have a SSoT for that? Instead of hardcoded the url of my lms?"*
@Suite("The fixture server address is declared once, not re-typed per suite")
struct FixtureAddressSSoTTests {

    /// Where the operator's LM Studio address may be written, and why.
    struct Declared {
        let path: String
        let count: Int
        let reason: String
    }

    /// Counts measured at the W24 commit by the rule below, not estimated.
    static let declared: [Declared] = [
        Declared(
            path: "Tests/AIKitTests/Support/WireFixtures.swift",
            count: 2,
            reason: "The SSoT itself: `fixtureServerRoot` and the `fixtureServerHostPort` taken from it."
        ),
        Declared(
            path: "Tests/AIKitTests/Wire/AIServerAddressTests.swift",
            count: 12,
            reason: """
                `AIServerAddress(validating:)` is the subject here, so its inputs are addresses \
                by definition — the good root, the same root with a trailing slash, the `/v1` \
                that must be refused, the bare `host:port` that must not be assumed to be http.
                """
        ),
        Declared(
            path: "Tests/AIKitTests/Wire/AIServerAddressReachTests.swift",
            count: 1,
            reason: """
                `AIServerAddress.reach` is the subject: the loopback rows are the classification \
                being asserted, and replacing them with a constant would hide WHICH address was \
                classified.
                """
        ),
        Declared(
            path: "Tests/AIKitTests/Settings/AIProviderRepositoryTests.swift",
            count: 9,
            reason: """
                A settings FILE is the subject. These addresses live inside TOML documents the \
                repository has to parse, plus the list of bad addresses it has to refuse, so they \
                are test data rather than a reference to the operator's server.
                """
        ),
        Declared(
            path: "Tests/AIKitTests/Wire/NoLocalhostFallbackRatchetTests.swift",
            count: 6,
            reason: """
                This file: the four expressions W21 deleted and the two shapes its rule must not \
                flag are quoted so a rotted detector goes red here rather than passing forever \
                (BR-EC-02). Declaring the enforcer to its own rule is the honest way round.
                """
        ),
    ]

    static let byPath: [String: Declared] = Dictionary(
        uniqueKeysWithValues: declared.map { ($0.path, $0) })

    @Test("no suite re-types the operator's LM Studio address")
    func theFixtureAddressIsNotRetyped() throws {
        var offenders: [String] = []
        var counted: [String: Int] = [:]

        for file in try NoLocalhostFallbackRatchetTests.swiftFiles(
            under: NoLocalhostFallbackRatchetTests.testsRoot
        ) {
            let path = NoLocalhostFallbackRatchetTests.relativeToRepo(file)
            let code = NoLocalhostFallbackRatchetTests.codeOnly(
                try String(contentsOf: file, encoding: .utf8))
            let hits = NoLocalhostFallbackRatchetTests.stringLiterals(in: code)
                .filter { $0.text.contains(fixtureServerHostPort) }
            guard !hits.isEmpty else { continue }
            counted[path] = hits.count

            if Self.byPath[path] == nil {
                offenders.append("\(path):\(hits[0].line) — \(hits.count) occurrence(s)")
            }
        }

        #expect(
            offenders.isEmpty,
            """
            W24: the operator's LM Studio address is `fixtureServerRoot` in \
            WireFixtures.swift, and a suite that needs it interpolates that \
            (`fixtureAddress(fixtureServerRoot, "v1")`) or uses \
            `fixtureServerHostPort` for a bare host:port. If the address is \
            genuinely the SUBJECT of a new suite, declare it above with its \
            reason. Offenders: \(offenders.joined(separator: " | "))
            """
        )

        for row in Self.declared {
            let found = counted[row.path] ?? 0
            #expect(
                found == row.count,
                "\(row.path) declares \(row.count) occurrence(s) of the fixture address and holds \(found)"
            )
        }
    }

    @Test("the rule still recognises the address it is for")
    func theAddressRuleStillMatches() {
        for spelling in [
            #"let a = "http://127.0.0.1:1234""#,
            #"let a = "http://127.0.0.1:1234/v1/chat/completions""#,
            #"let a = "127.0.0.1:1234""#,
        ] {
            let hits = NoLocalhostFallbackRatchetTests.stringLiterals(
                in: NoLocalhostFallbackRatchetTests.codeOnly(spelling)
            ).filter { $0.text.contains(fixtureServerHostPort) }
            #expect(!hits.isEmpty, "the address rule no longer recognises: \(spelling)")
        }

        for allowed in [
            #"let a = fixtureAddress(fixtureServerRoot, "v1")"#,
            #"let a = "http://127.0.0.1:8080""#,
            #"// it used to be "http://127.0.0.1:1234" here"#,
        ] {
            let hits = NoLocalhostFallbackRatchetTests.stringLiterals(
                in: NoLocalhostFallbackRatchetTests.codeOnly(allowed)
            ).filter { $0.text.contains(fixtureServerHostPort) }
            #expect(hits.isEmpty, "the address rule flags something it should not: \(allowed)")
        }
    }
}

import CoreKit
import Foundation

// MARK: - ClaudeCodeStreamJSONParser

/// Parses the newline-delimited JSON stream emitted by
/// `claude --output-format stream-json`.
///
/// Each line of stdout is a self-contained JSON object with a
/// top-level `type` discriminator. Recognized shapes:
///
/// - `{"type":"system","subtype":"init","session_id":"...","model":"..."}`
///     → ``StreamEvent/Kind/system(subtype:sessionID:)``
/// - `{"type":"assistant","message":{"content":[{"type":"text","text":"..."}], ...}}`
///     → one ``StreamEvent/Kind/assistantText(_:)`` per text block
///       plus ``StreamEvent/Kind/toolUse(id:name:input:)`` per tool_use block
/// - `{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"...","content":"..."}]}}`
///     → ``StreamEvent/Kind/toolResult(callID:output:isError:)``
/// - `{"type":"result","subtype":"success","result":"...","total_cost_usd":0.01,"is_error":false}`
///     → ``StreamEvent/Kind/usage(inputTokens:outputTokens:costUSD:)`` (if usage
///       present) plus ``StreamEvent/Kind/result(isError:summary:costUSD:)``
///
/// Malformed lines are emitted as ``StreamEvent/Kind/parseError(reason:)``
/// so nothing is silently dropped — every stdout byte accounts to an event.
struct ClaudeCodeStreamJSONParser: StreamParsing {

    private var buffer = LineBuffer()

    init() {}

    // MARK: - StreamParsing

    mutating func consume(_ chunk: String) -> [StreamEvent] {
        buffer.append(chunk).flatMap(Self.parseLine)
    }

    mutating func flush() -> [StreamEvent] {
        guard let leftover = buffer.drain() else { return [] }
        return Self.parseLine(leftover)
    }

    // MARK: - Line-level parsing

    /// The frame types this parser reads; any other `type` is reported as a parse error.
    private enum FrameType: String {
        case system, assistant, user, result
    }

    private static let codec = JSONCodec()

    private static func parseLine(_ line: String) -> [StreamEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        guard let data = trimmed.data(using: .utf8) else {
            return [StreamEvent(kind: .parseError(reason: "line is not valid utf-8"), raw: line)]
        }

        guard let frame = decodedObject(data), let type = frame["type"]?.stringValue.flatMap(FrameType.init(rawValue:)) else {
            return [
                StreamEvent(
                    kind: .parseError(reason: "not a JSON object with a `type` field"),
                    raw: line
                ),
            ]
        }

        switch type {
        case .system: return [parseSystem(frame, raw: line)]
        case .assistant: return parseAssistant(frame, raw: line)
        case .user: return parseUser(frame, raw: line)
        case .result: return parseResult(frame, raw: line)
        }
    }

    /// The line's members, or nil when it is not a JSON object: the caller reports that as a parse error.
    private static func decodedObject(_ data: Data) -> [String: JSONValue]? {
        do {
            return try codec.decode(JSONValue.self, from: data).objectValue
        } catch {
            return nil
        }
    }

    // MARK: - Per-type handlers

    private static func parseSystem(_ obj: [String: JSONValue], raw: String) -> StreamEvent {
        let subtype = (obj["subtype"]?.stringValue) ?? "unknown"
        let session = obj["session_id"]?.stringValue
        return StreamEvent(kind: .system(subtype: subtype, sessionID: session), raw: raw)
    }

    private static func parseAssistant(_ obj: [String: JSONValue], raw: String) -> [StreamEvent] {
        guard let message = obj["message"]?.objectValue else {
            return [
                StreamEvent(
                    kind: .parseError(reason: "assistant event missing `message`"),
                    raw: raw
                ),
            ]
        }
        var events: [StreamEvent] = []
        events.append(contentsOf: parseContentBlocks(message["content"], raw: raw, direction: .assistant))
        if let usage = message["usage"]?.objectValue {
            events.append(makeUsageEvent(usage: usage, costUSD: nil, raw: raw))
        }
        return events
    }

    private static func parseUser(_ obj: [String: JSONValue], raw: String) -> [StreamEvent] {
        guard let message = obj["message"]?.objectValue else {
            return [
                StreamEvent(
                    kind: .parseError(reason: "user event missing `message`"),
                    raw: raw
                ),
            ]
        }
        return parseContentBlocks(message["content"], raw: raw, direction: .user)
    }

    private static func parseResult(_ obj: [String: JSONValue], raw: String) -> [StreamEvent] {
        let isError = obj["is_error"]?.boolValue ?? false
        let summary = obj["result"]?.stringValue
        // Claude Code has emitted either `cost_usd` or `total_cost_usd`
        // across versions — accept both to insulate downstream from the drift.
        let cost = obj["total_cost_usd"]?.doubleValue ?? obj["cost_usd"]?.doubleValue

        var events: [StreamEvent] = []
        if let usage = obj["usage"]?.objectValue {
            events.append(makeUsageEvent(usage: usage, costUSD: cost, raw: raw))
        }
        events.append(
            StreamEvent(
                kind: .result(isError: isError, summary: summary, costUSD: cost),
                raw: raw
            ))
        return events
    }

    // MARK: - Content blocks

    private enum Direction { case assistant, user }

    private static func parseContentBlocks(
        _ content: JSONValue?,
        raw: String,
        direction: Direction
    ) -> [StreamEvent] {
        // `content` may be a JSON string (short form) or an array of blocks.
        if let text = content?.stringValue {
            return [StreamEvent(kind: direction == .assistant ? .assistantText(text) : .userText(text), raw: raw)]
        }
        guard let blocks = content?.objectsValue else {
            return []
        }

        var events: [StreamEvent] = []
        for block in blocks {
            guard let blockType = block["type"]?.stringValue else { continue }
            switch blockType {
            case "text":
                if let text = block["text"]?.stringValue {
                    events.append(
                        StreamEvent(
                            kind: direction == .assistant ? .assistantText(text) : .userText(text),
                            raw: raw
                        ))
                }
            case "tool_use":
                let id = block["id"]?.stringValue
                let name = block["name"]?.stringValue ?? "unknown"
                let input = encodeInline(block["input"]) ?? ""
                events.append(
                    StreamEvent(
                        kind: .toolUse(id: id, name: name, input: input),
                        raw: raw
                    ))
            case "tool_result":
                let callID = block["tool_use_id"]?.stringValue
                let isError = block["is_error"]?.boolValue ?? false
                let output = extractToolResultContent(block["content"])
                events.append(
                    StreamEvent(
                        kind: .toolResult(callID: callID, output: output, isError: isError),
                        raw: raw
                    ))
            default:
                events.append(
                    StreamEvent(
                        kind: .raw("unknown content block type: \(blockType)"),
                        raw: raw
                    ))
            }
        }
        return events
    }

    private static func extractToolResultContent(_ content: JSONValue?) -> String {
        if let s = content?.stringValue { return s }
        if let blocks = content?.objectsValue {
            return blocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }
        return encodeInline(content) ?? ""
    }

    private static func makeUsageEvent(
        usage: [String: JSONValue],
        costUSD: Double?,
        raw: String
    ) -> StreamEvent {
        let input = usage["input_tokens"]?.intValue ?? 0
        let output = usage["output_tokens"]?.intValue ?? 0
        return StreamEvent(
            kind: .usage(inputTokens: input, outputTokens: output, costUSD: costUSD),
            raw: raw
        )
    }

    /// A value as the compact text downstream consumers show verbatim: a string as itself, anything else as JSON.
    private static func encodeInline(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        if let text = value.stringValue { return text }
        do {
            return String(data: try codec.encode(value), encoding: .utf8)
        } catch {
            return nil
        }
    }
}

private extension JSONValue {
    /// An array whose every element is an object.
    var objectsValue: [[String: JSONValue]]? {
        guard let elements = arrayValue else { return nil }
        let objects = elements.compactMap(\.objectValue)
        return objects.count == elements.count ? objects : nil
    }
}

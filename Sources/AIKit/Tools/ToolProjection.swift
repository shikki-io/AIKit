import CoreKit
import Foundation
import SwiftMCPCore

// MARK: - ToolGrant

/// Which bound tools a caller may offer its model (BR-TL-07).
///
/// The seam a caller's capability grants adapt to: a read-only @db grant becomes a ``ToolGrant`` naming the read
/// tools, so the loop never offers a tool the grant does not carry.
public struct ToolGrant: Sendable {
    private let predicate: @Sendable (BoundTool) -> Bool

    public init(permits: @escaping @Sendable (BoundTool) -> Bool) {
        self.predicate = permits
    }

    /// Whether the grant carries `tool`.
    public func permits(_ tool: BoundTool) -> Bool { predicate(tool) }

    /// Every bound tool.
    public static let all = ToolGrant { _ in true }

    /// Exactly the tools with these names.
    public static func only(_ names: Set<String>) -> ToolGrant {
        ToolGrant { names.contains($0.name) }
    }

    /// Every tool of these clients.
    public static func clients(_ ids: Set<String>) -> ToolGrant {
        ToolGrant { ids.contains($0.clientID) }
    }
}

// MARK: - ToolProjection

/// A tool the projection could not write as an OpenAI `function`, and why. Named, never silent (BR-TL-07).
public struct ToolProjectionWarning: Sendable, Equatable, CustomStringConvertible {
    public let tool: String
    public let clientID: String
    public let reason: String

    public var description: String { "'\(tool)' of '\(clientID)' was not offered: \(reason)" }
}

/// One tool as the model sees it: the wire name it calls and the bound tool that answers.
public struct ProjectedTool: Sendable, Equatable {
    /// The name the model calls: the server's name written within the `[A-Za-z0-9_-]{1,64}` an OpenAI `function` accepts.
    public let wireName: String
    public let bound: BoundTool
    public let function: AITool
}

/// The loop's toolset as the native OpenAI `tools` array, bounded by a grant (BR-TL-06, BR-TL-07).
///
/// Pure and deterministic: the same bound tools and the same grant give the same bytes.
public struct ToolProjection: Sendable, Equatable {
    public let tools: [ProjectedTool]
    public let warnings: [ToolProjectionWarning]

    /// The array a request carries.
    public var functions: [AITool] { tools.map(\.function) }

    /// What this projection costs in a request, in characters: every name, description and schema it carries.
    ///
    /// Characters rather than tokens because a tokeniser is not available here and a token count would be a guess
    /// presented as a measurement; the working conversion for the local models in use is about four to one. This is
    /// re-sent on every turn of a run, so it is the figure that decides whether a local model is usable at all.
    public var characterCount: Int {
        functions.reduce(0) { $0 + $1.name.count + $1.description.count + $1.parametersSchema.count }
    }

    /// The tool the model's `wireName` call names.
    public func resolve(wireName: String) -> ProjectedTool? {
        tools.first { $0.wireName == wireName }
    }

    public static func project(_ bound: [BoundTool], grant: ToolGrant = .all) -> ToolProjection {
        var projected: [ProjectedTool] = []
        var warnings: [ToolProjectionWarning] = []
        var taken: Set<String> = []
        for tool in bound where grant.permits(tool) {
            let wire = wireName(for: tool.name, avoiding: taken)
            do {
                let schema = try parametersSchema(of: tool.descriptor)
                taken.insert(wire)
                projected.append(
                    ProjectedTool(
                        wireName: wire,
                        bound: tool,
                        function: AITool(
                            name: wire, description: tool.descriptor.description, parametersSchema: schema)
                    )
                )
            } catch let reason as UnprojectableSchema {
                warnings.append(
                    ToolProjectionWarning(tool: tool.name, clientID: tool.clientID, reason: reason.message))
            } catch {
                warnings.append(
                    ToolProjectionWarning(tool: tool.name, clientID: tool.clientID, reason: "\(error)"))
            }
        }
        return ToolProjection(tools: projected, warnings: warnings)
    }

    private struct UnprojectableSchema: Error {
        let message: String
    }

    /// A server's name within the characters a provider accepts, and unique among those already taken.
    static func wireName(for name: String, avoiding taken: Set<String>) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        var base = String(name.map { allowed.contains($0) ? $0 : "_" }.prefix(64))
        if base.isEmpty { base = "tool" }
        guard taken.contains(base) else { return base }
        var suffix = 2
        while taken.contains(String(base.prefix(60)) + "_\(suffix)") { suffix += 1 }
        return String(base.prefix(60)) + "_\(suffix)"
    }

    /// A tool's input schema as the JSON Schema object an OpenAI `function` carries. Written through the fleet codec,
    /// whose sorted keys make the bytes the same on every host.
    private static func parametersSchema(of descriptor: MCPToolDescriptor) throws -> String {
        guard case .object(var schema) = descriptor.inputSchema else {
            throw UnprojectableSchema(message: "its input schema is not a JSON object")
        }
        if let declared = schema["type"] {
            guard declared.stringValue == "object" else {
                throw UnprojectableSchema(message: "its input schema has type \(declared.stringValue ?? "?"), not object")
            }
        } else {
            schema["type"] = .string("object")
        }
        if let properties = schema["properties"] {
            guard properties.objectValue != nil else {
                throw UnprojectableSchema(message: "its input schema's properties is not an object")
            }
        } else {
            schema["properties"] = .object([:])
        }
        let rendered = try JSONCodec().encode(JSONValue.object(schema))
        guard let text = String(bytes: rendered, encoding: .utf8) else {
            throw UnprojectableSchema(message: "the rendered schema is not valid UTF-8")
        }
        return text
    }
}

extension ToolLoop {
    /// The toolset a caller with `grant` may offer its model.
    public func projection(grant: ToolGrant = .all) -> ToolProjection {
        ToolProjection.project(tools, grant: grant)
    }
}

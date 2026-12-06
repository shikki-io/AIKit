import CoreKit
import Foundation

/// The modules whose graphs make up the surface. `AIKit` is the package's one library door; `AIKitMLX` is the optional
/// on-device half, whose three symbols BR-AIL-21 pins separately.
let modules = ["AIKit", "AIKitMLX"]

/// The `kind.identifier` of one symbol, e.g. `swift.enum.case`.
struct SymbolKind: Decodable {
    let identifier: String
}

/// The mangled USR of one symbol — the only thing that always separates two
/// renderings that collide.
struct SymbolIdentifier: Decodable {
    let precise: String
}

/// One symbol, decoded from a SwiftPM symbol graph.
struct GraphSymbol: Decodable {
    let kind: SymbolKind
    let identifier: SymbolIdentifier
    let pathComponents: [String]
}

/// A SwiftPM symbol graph, reduced to what a surface rendering needs.
struct SymbolGraph: Decodable {
    let symbols: [GraphSymbol]
}

/// One rendered symbol, before the collision suffix is decided.
struct RenderedSymbol {
    let kind: String
    let path: String
    let usr: String

    /// The identity a collision is measured on: two symbols that render to the
    /// same kind and path need their USRs printed to be told apart.
    var collisionKey: String { "\(kind)\u{0}\(path)" }
}

/// A rendering failure that names the file it could not read, rather than
/// exiting on a bare `nil`.
struct RenderFailure: Error, CustomStringConvertible {
    let description: String
}

/// Render every module's graph in `directory`, sorted and de-duplicated.
func render(directory: URL) throws -> [String] {
    var lines: [String] = []
    for module in modules {
        let path = directory.appending(path: "\(module).symbols.json")
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw RenderFailure(description: "no symbol graph for \(module) at \(path.path)")
        }
        let data = try Data(contentsOf: path)
        let graph: SymbolGraph
        do {
            graph = try JSONCodec().decode(SymbolGraph.self, from: data)
        } catch {
            throw RenderFailure(
                description:
                    "could not decode the symbol graph for \(module) at \(path.path): \(error)"
            )
        }

        let rows: [RenderedSymbol] = graph.symbols.map { symbol in
            let raw = symbol.kind.identifier
            let kind = raw.hasPrefix("swift.") ? String(raw.dropFirst("swift.".count)) : raw
            return RenderedSymbol(
                kind: kind,
                path: symbol.pathComponents.joined(separator: "."),
                usr: symbol.identifier.precise
            )
        }

        var counts: [String: Int] = [:]
        for row in rows { counts[row.collisionKey, default: 0] += 1 }

        for row in rows {
            let suffix = (counts[row.collisionKey] ?? 0) > 1 ? "  [\(row.usr)]" : ""
            lines.append("\(module)  \(row.kind)  \(row.path)\(suffix)")
        }
    }
    return Array(Set(lines)).sorted()
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 1 else {
    FileHandle.standardError.write(Data("usage: public-api-render <symbol-graph-dir>\n".utf8))
    exit(2)
}

do {
    let rendered = try render(directory: URL(filePath: arguments[0]))
    print(rendered.joined(separator: "\n"))
} catch {
    FileHandle.standardError.write(Data("public-api-render: \(error)\n".utf8))
    exit(1)
}

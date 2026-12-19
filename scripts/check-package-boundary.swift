import Foundation

struct Dependency: Decodable {
    let identity: String
    let name: String
    let url: String?
    let dependencies: [Dependency]

    var identifiers: [String] {
        [identity, name] + [url].compactMap { $0 } + dependencies.flatMap(\.identifiers)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 4 else {
    fail("usage: swift scripts/check-package-boundary.swift MANIFEST_JSON LOCK GRAPH_JSON")
}

let manifestPath = CommandLine.arguments[1]
let lockPath = CommandLine.arguments[2]
let graphPath = CommandLine.arguments[3]
let manifestBytes = try Data(contentsOf: URL(fileURLWithPath: manifestPath))
guard var manifest = try JSONSerialization.jsonObject(with: manifestBytes) as? [String: Any] else {
    fail("Invalid package manifest JSON.")
}
// SwiftPM includes the checkout directory in the root package description.
manifest.removeValue(forKey: "packageKind")
let manifestText = String(
    decoding: try JSONSerialization.data(withJSONObject: manifest), as: UTF8.self)
let lockText = try String(contentsOfFile: lockPath, encoding: .utf8)
let graphBytes = try Data(contentsOf: URL(fileURLWithPath: graphPath))
let graph = try JSONDecoder().decode(Dependency.self, from: graphBytes)
let dependencyIdentifiers = graph.dependencies.flatMap(\.identifiers).joined(separator: "\n")

let forbidden =
    #/
    (?i)opalbasecore|opalbasecompatibility|opalfusion|cashfusion|mosaic|opalhedge
    /#
let checks = [
    (manifestPath, manifestText),
    (lockPath, lockText),
    (graphPath, dependencyIdentifiers),
]
for (path, content) in checks {
    if let match = content.firstMatch(of: forbidden) {
        fail("\(path): forbidden package, product or target: \(match.output)")
    }
}

guard let products = manifest["products"] as? [[String: Any]],
    products.count == 1,
    let product = products.first,
    product["name"] as? String == "OpalBase",
    product["targets"] as? [String] == ["OpalBase"],
    let type = product["type"] as? [String: Any],
    type.keys.contains("library")
else {
    fail("Expected one library product named OpalBase backed by the OpalBase target.")
}

print("OpalBase package boundary passed.")

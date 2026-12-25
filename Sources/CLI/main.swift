import Foundation
import StudioKit

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
\(Studio.name) \(Studio.version)
  \(Studio.cli) --version
  \(Studio.cli) demo --out <new.\(Studio.projectExtension)>
  \(Studio.cli) inspect <project>
  \(Studio.cli) preview <project>
  \(Studio.cli) export <project> --out <file.facetrack|file.json|file.csv|file.gltf|file.glb>
\(Engine.help)
\(StudioBench.usage)
\(StudioLink.usage)
\(HistoryCommand.usage)
\(CaptureCommand.usage)
"""

func read(_ path: String) throws -> Project {
    try Project.read(Data(contentsOf: URL(fileURLWithPath: path)))
}

/// Protect recording bundles and inputs reached through symbolic links, hard links or other names.
private func checkOutputPaths(_ arguments: [String]) throws {
    func identity(_ path: String) -> (dev_t, ino_t)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return (info.st_dev, info.st_ino)
    }
    for i in arguments.indices.dropLast() where arguments[i] == "--out" {
        let path = arguments[i + 1]
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath()
        guard !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix(".facecapture") }) else {
            throw StudioError("Choose an output outside the capture bundle.")
        }
        guard let destination = identity(path) else { continue }
        for j in arguments.indices.dropFirst() where j != i + 1 {
            if let input = identity(arguments[j]), input == destination {
                throw StudioError(verbatim: "Choose another output. \(path) is also an input of this command.")
            }
        }
    }
}

func execute() throws -> String {
    try checkOutputPaths(args)
    if args.first == "history" {
        return try HistoryCommand.run(Array(args.dropFirst()),tool:Studio.cli,
                                      extensions:[Studio.projectExtension,"facestyle"]) { bytes,ext in
            if ext == "facestyle" {
                _ = try FaceStyle.read(bytes)
            } else if ext.isEmpty, let object = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                      object["format"] == nil {
                _ = try FaceStyle.read(bytes)
            } else {
                _ = try Project.read(bytes)
            }
        }
    }
    if args.first == "link" { return try StudioLink.run(Array(args.dropFirst()),tool:Studio.cli) }
    if args.first == "bench" { return try StudioBench.run(Array(args.dropFirst())) }
    if let command = args.first, CaptureCommand.names.contains(command) { return try CaptureCommand.run(args) }
    switch args.first {
    case nil, "-h", "help", "--help":
        return usage
    case "--version" where args.count == 1:
        return "\(Studio.cli) \(Studio.version)"
    case "demo" where args.count == 3 && args[1] == "--out":
        let output = URL(fileURLWithPath: args[2])
        guard output.pathExtension.lowercased() == Studio.projectExtension else {
            throw StudioError("Choose a new .\(Studio.projectExtension) file.")
        }
        try Project().encoded().write(to: output, options: .withoutOverwriting)
        return args[2]
    case "inspect" where args.count == 2 && URL(fileURLWithPath: args[1]).pathExtension.lowercased() == Studio.projectExtension:
        let p = try read(args[1])
        let summary: [String:Any] = ["format":p.format, "version":p.version, "name":p.name, "values":p.values, "inputBytes":p.input?.count ?? 0]
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .prettyPrinted])
        return String(decoding: data, as: UTF8.self)
    case "preview" where args.count == 2:
        let view = try Engine.preview(read(args[1]), mode: 0, time: 0.25)
        return (view.metrics + [("Triangles", String(view.mesh.vertices.count / 3))])
            .map { "\($0.0)\t\($0.1)" }.joined(separator: "\n")
    case "export" where args.count == 4 && args[2] == "--out":
        let source = URL(fileURLWithPath: args[1]).absoluteURL.standardizedFileURL
        let output = URL(fileURLWithPath: args[3])
        let history = try HistoryTimeline(data: Data(contentsOf: source), tool: Studio.cli)
        if FileManager.default.fileExists(atPath: output.path) {
            // Linked rigs and timing files may themselves have valid export extensions.
            let linked = history.references.compactMap { reference -> String? in
                guard ["current", "changed"].contains(reference.status(relativeTo: source)) else { return nil }
                return source.deletingLastPathComponent().appendingPathComponent(reference.path).path
            }
            try checkOutputPaths(args + linked)
        }
        try Engine.export(Project.read(history.current), to: output)
        return args[3]
    default:
        return try Engine.run(args)
    }
}

do {
    let result = try execute()
    if !result.isEmpty { print(result) }
}
catch {
    FileHandle.standardError.write(Data(("\(Studio.cli): \(error.localizedDescription)\n").utf8))
    exit(1)
}

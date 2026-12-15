import Foundation

extension CaptureAlignment {
    static let usage = """
      align-capture <bundle.facecapture> (--project <line.faceproject> | --track <track.facetrack|track.json>)
          [--range FIRST:LAST|words:FIRST:LAST|longest] [--require-offset] [--json]
    """

    static func run(_ arguments: [String]) throws -> String {
        var args = arguments.dropFirst()
        let bad = StudioError(usage)
        guard let name = args.popFirst(), !name.isEmpty, !name.hasPrefix("--") else { throw bad }
        var options = Set<String>(), paths = [String:String]()
        while let option = args.popFirst() {
            guard options.insert(option).inserted else { throw bad }
            switch option {
            case "--json","--require-offset": continue
            case "--project","--track","--range":
                guard let path = args.popFirst(), !path.isEmpty, !path.hasPrefix("--") else { throw bad }
                paths[option] = path
            default: throw bad
            }
        }
        guard (paths["--project"] == nil) != (paths["--track"] == nil) else { throw bad }
        let take = try CaptureImport.read(URL(fileURLWithPath:name))
        let range = try CaptureCommand.range(paths["--range"],in:take)
        let report: Report
        if let path = paths["--project"] {
            let history = try HistoryTimeline(data:Data(contentsOf:URL(fileURLWithPath:path)),tool:Studio.cli)
            report = try review(take,with:Project.read(history.current),frames:range)
        } else if let path = paths["--track"] {
            report = try ReferenceTrack(contentsOf:URL(fileURLWithPath:path)).review(take,frames:range)
        } else { throw bad }
        if options.contains("--require-offset"), report.offsetMS == nil { throw StudioError(report.outcome.message) }
        if options.contains("--json") { return try report.json() }
        return report.summary
    }
}

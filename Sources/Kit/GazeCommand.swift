import Foundation

enum GazeCommand {
    static let usage = """
    gaze-edit <new|targets.json|project.faceproject> <seconds> <edit> --out <new file of same kind>
        set ID X,Y,Z VX,VY,VZ SALIENCE | remove ID | release | head X,Y,Z RX,RY,RZ | head none | delete
        Positions use metres, velocities m/s and head rotation degrees. Start with new for a JSON timeline.
      gaze-export <project.faceproject> --out <new.targets.json>
      gaze-review <project.faceproject> <seconds>
    """

    private struct Review: Encodable {
        let snapshot: GazeSnapshot
        let isKey: Bool
        let attendedID: UInt32?
    }

    static func run(_ args: [String]) throws -> String {
        let error = StudioError(usage)
        guard args.count >= 3 else { throw error }
        let input = URL(fileURLWithPath:args[1])
        let document = input.pathExtension.lowercased() == Studio.projectExtension
        if args[0] == "gaze-review" {
            guard args.count == 3, document, let t = Double(args[2]) else { throw error }
            let project = try Project.read(Data(contentsOf:input))
            let cursor = try GazeCursor(project.gazeTargets ?? [], at:t)
            let session = try Engine.Session(project)
            guard t <= session.duration, session.duration > 0 else { throw StudioError("Choose a time within the line.") }
            let report = Review(snapshot:cursor.snapshot, isKey:cursor.isKey,
                                attendedID:session.attendedTarget(at:t/session.duration))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            return String(decoding:try encoder.encode(report),as:UTF8.self)
        }
        guard args[args.count-2] == "--out", let destination = args.last, !destination.isEmpty else { throw error }
        let output = URL(fileURLWithPath:destination)
        let ext = output.pathExtension.lowercased()
        if args[0] == "gaze-export" {
            guard document, args.count == 4, ext == "json" else { throw error }
            let project = try Project.read(Data(contentsOf:input))
            try GazeSnapshot.encoded(project.gazeTargets ?? []).write(to:output,options:.withoutOverwriting)
            return destination
        }
        guard args.count >= 6, let time = Double(args[2]) else { throw error }
        let edit = Array(args.dropFirst(3).dropLast(2))
        if document {
            guard ext == Studio.projectExtension else { throw error }
            var history = try HistoryTimeline(data:Data(contentsOf:input),tool:Studio.cli)
            var project = try Project.read(history.current)
            let changed = try modifying(project.gazeTargets ?? [],at:time,edit:edit)
            project.gazeTargets = changed.isEmpty ? nil : changed
            try history.record(project.encoded(),op:"Edit Gaze Snapshot")
            try history.encoded().write(to:output,options:.withoutOverwriting)
        } else {
            guard ext == "json", args[1] == "new" || input.pathExtension.lowercased() == "json" else { throw error }
            let keys = args[1] == "new" ? [] : try GazeSnapshot.read(Data(contentsOf:input))
            let changed = try modifying(keys,at:time,edit:edit)
            try GazeSnapshot.encoded(changed).write(to:output,options:.withoutOverwriting)
        }
        return destination
    }

    private static func modifying(_ keys: [GazeSnapshot], at time: Double, edit: [String]) throws -> [GazeSnapshot] {
        let cursor = try GazeCursor(keys,at:time)
        var draft = cursor.snapshot
        let error = StudioError(usage)
        func xyz(_ value: String) throws -> SIMD3<Double> {
            let parts = value.split(separator:",",omittingEmptySubsequences:false)
            let values = parts.compactMap { Double($0.trimmingCharacters(in:.whitespaces)) }
            guard parts.count == 3, values.count == 3, values.allSatisfy(\.isFinite) else {
                throw StudioError("Supply three finite, comma-separated coordinates.")
            }
            return SIMD3(values)
        }
        switch edit.first {
        case "set" where edit.count == 5:
            guard let id = UInt32(edit[1]), let weight = Double(edit[4]) else { throw error }
            let target = try GazeTarget(id:id,position:xyz(edit[2]),velocity:xyz(edit[3]),salience:weight)
            if let i = draft.targets.firstIndex(where: { $0.id == id }) { draft.targets[i] = target }
            else { draft.targets.append(target) }
        case "remove" where edit.count == 2:
            guard let id = UInt32(edit[1]), let i = draft.targets.firstIndex(where: { $0.id == id }) else {
                throw StudioError("That target is absent at the selected time.")
            }
            draft.targets.remove(at:i)
        case "release" where edit.count == 1:
            draft.targets.removeAll()
        case "head" where edit.count == 2 && edit[1] == "none":
            draft.head = nil
        case "head" where edit.count == 3:
            draft.head = try HeadTransform(position:xyz(edit[1]),rotation:xyz(edit[2]) * (Double.pi/180))
        case "delete" where edit.count == 1:
            return try cursor.deleting()
        default: throw error
        }
        return try cursor.saving(draft)
    }
}

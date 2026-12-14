import Foundation

/// A playhead positioned in an already validated timeline. Edits always
/// replace one whole snapshot, leaving preceding motion and later keys intact.
public struct GazeCursor: Sendable {
    public let snapshot: GazeSnapshot
    public let isKey: Bool
    public let previousTime, nextTime: Double?
    private let keys: [GazeSnapshot]
    private let index: Int

    public init(_ events: [GazeSnapshot], at seconds: Double) throws {
        guard (0...600).contains(seconds) else { throw StudioError("Use a gaze time from 0 to 600 seconds.") }
        keys = events
        var low = 0, high = events.count
        while low < high {
            let mid = low + (high-low)/2
            if events[mid].time < seconds { low = mid + 1 } else { high = mid }
        }
        // Seeking an existing key via time / duration * duration can shift it
        // by a floating-point unit. Prefer the exact time on either side.
        let match = [low, low-1].first { i in
            events.indices.contains(i) && abs(events[i].time - seconds) <= 2 * seconds.ulp
        }
        index = match ?? low
        isKey = match != nil
        previousTime = index == 0 ? nil : events[index-1].time
        let next = index + (isKey ? 1 : 0)
        nextTime = events.indices.contains(next) ? events[next].time : nil
        if let match {
            snapshot = events[match]
        } else if low > 0 {
            var active = events[low-1]
            let elapsed = seconds - active.time
            active.time = seconds
            for i in active.targets.indices {
                let offset = active.targets[i].velocity * elapsed
                active.targets[i].position += offset
            }
            snapshot = active
        } else {
            snapshot = GazeSnapshot(time: seconds, targets: [])
        }
    }

    public func saving(_ draft: GazeSnapshot) throws -> [GazeSnapshot] {
        guard draft.time == snapshot.time else { throw StudioError("Edit the snapshot at the selected time.") }
        var updated = keys
        if isKey { updated[index] = draft }
        else { updated.insert(draft, at: index) }
        try GazeSnapshot.validate(updated)
        return updated
    }

    public func deleting() throws -> [GazeSnapshot] {
        guard isKey else { throw StudioError("There is no snapshot at this time.") }
        var updated = keys
        updated.remove(at: index)
        return updated
    }
}

public extension GazeSnapshot {
    mutating func addTarget() throws {
        guard targets.count < 8, let id = (UInt32(1)...8).first(where: { candidate in
            !targets.contains { $0.id == candidate }
        }) else { throw StudioError("A snapshot can contain up to eight targets.") }
        targets.append(GazeTarget(id:id, position:(head?.position ?? .zero) + [0.4,0.05,2]))
    }

    static func encoded(_ events: [Self]) throws -> Data {
        try validate(events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(events)
    }
}

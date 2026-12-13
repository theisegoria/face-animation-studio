import Foundation

/// The events Face Capture and the studio exchange on a live link connection.
///
///     {"type":"event","name":"face","seq":12,"frame":"<base64 of one 424-byte frames.bin record>"}
///     {"type":"event","name":"ping","id":3}      phone → Mac, once a second
///     {"type":"event","name":"pong","id":3}      Mac → phone, at once
///
/// A frame event is the capture file's own record, so the studio converts a live frame exactly as it converts a take.
public enum FaceLive {
    public static let format = "io.github.theisegoria.facecapture.live"

    public enum Event: Equatable, Sendable {
        case frame(sequence: Int, FaceFrame)
        case ping(Int)
        case pong(Int)
    }

    private struct Wire: Codable {
        var type: String
        var name: String
        var seq: Int?
        var id: Int?
        var frame: String?
    }

    public static func encode(_ event: Event) -> Data {
        let wire: Wire
        switch event {
        case .frame(let sequence, let frame):
            wire = Wire(type: "event", name: "face", seq: sequence, frame: FaceFrameFile.record(frame).base64EncodedString())
        case .ping(let id): wire = Wire(type: "event", name: "ping", id: id)
        case .pong(let id): wire = Wire(type: "event", name: "pong", id: id)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(wire)) ?? Data()
    }

    public static func decode(_ data: Data) throws -> Event {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), wire.type == "event" else {
            throw CaptureError("The live event could not be read.")
        }
        switch wire.name {
        case "ping": if let id = wire.id { return .ping(id) }
        case "pong": if let id = wire.id { return .pong(id) }
        case "face":
            if let sequence = wire.seq, let text = wire.frame, let record = Data(base64Encoded: text), record.count == FaceFrame.recordBytes {
                let frames = try FaceFrameFile.decode(FaceFrameFile.header(count: 1) + record)
                return .frame(sequence: sequence, frames[0])
            }
        default: break
        }
        throw CaptureError("The live event \(wire.name) is not one this studio knows.")
    }

    /// Round-trip times from pings, for the latency the phone shows.
    public struct Latency: Sendable, Equatable {
        private var sent = [Int: Double]()
        public private(set) var samples = [Double]()
        public init() {}

        public mutating func sent(_ id: Int, at time: Double) { sent[id] = time }

        public mutating func answered(_ id: Int, at time: Double) {
            guard let start = sent.removeValue(forKey: id), time >= start else { return }
            samples.append(time - start)
            if samples.count > 600 { samples.removeFirst(samples.count - 600) }
        }

        /// The median round trip in seconds, or nil before the first answer.
        public var median: Double? {
            guard !samples.isEmpty else { return nil }
            let ordered = samples.sorted(), middle = ordered.count / 2
            return ordered.count.isMultiple(of: 2) ? (ordered[middle - 1] + ordered[middle]) / 2 : ordered[middle]
        }
    }
}

import Foundation
import FaceRuntime

/// All angles in these editor settings are degrees, all times are seconds.
public struct GazeSettings: Codable, Equatable, Sendable {
    public var pursuit = 30.0, catchUp = 4.0, headThreshold = 20.0, eyeLimit = 35.0
    public var dwell = 0.65, glanceProbability = 0.12, salienceWeight = 1.0
    public var baseDuration = 0.032, peakSpeed = 650.0
    public init() {}

    public func duration(degrees: Double) -> Double { baseDuration + 1.5 * abs(degrees) / peakSpeed }
    public func peak(degrees: Double) -> Double { 1.5 * abs(degrees) / duration(degrees: degrees) }

    var native: face_gaze_style {
        face_gaze_style(pursuit_deg_s: pursuit, catchup_deg: catchUp, head_threshold_deg: headThreshold,
                        eye_limit_deg: eyeLimit, dwell_s: dwell, glance_probability: glanceProbability,
                        salience_weight: salienceWeight, base_s: baseDuration, peak_deg_s: peakSpeed)
    }
    func validate() throws {
        var state = face_gaze()
        guard face_gaze_init(&state, 0, native) == 1 else { throw StudioError("Invalid gaze settings.") }
    }
}

public struct GazeTarget: Codable, Equatable, Sendable, Identifiable {
    public var id: UInt32
    public var position: SIMD3<Double>
    public var velocity: SIMD3<Double>
    public var salience: Double
    public init(id: UInt32, position: SIMD3<Double>, velocity: SIMD3<Double> = .zero, salience: Double = 1) {
        self.id = id
        self.position = position
        self.velocity = velocity
        self.salience = salience
    }
}

public struct HeadTransform: Codable, Equatable, Sendable {
    public var position: SIMD3<Double>
    public var rotation: SIMD3<Double>
    public init(position: SIMD3<Double> = .zero, rotation: SIMD3<Double> = .zero) {
        self.position = position
        self.rotation = rotation
    }
}

public struct GazeSnapshot: Codable, Equatable, Sendable {
    public var time: Double
    public var targets: [GazeTarget]
    public var head: HeadTransform?
    public init(time: Double, targets: [GazeTarget], head: HeadTransform? = nil) {
        self.time = time
        self.targets = targets
        self.head = head
    }
    public static let demo = [
        Self(time: 0, targets: [.init(id: 1, position: [-0.8,0.05,2], velocity: [0.7,0.12,0])]),
        Self(time: 1, targets: [.init(id: 2, position: [1.5,0.32,2], velocity: [-0.35,-0.4,0])]),
        Self(time: 1.8, targets: [])
    ]

    public static func read(_ data: Data) throws -> [Self] {
        let events = try JSONDecoder().decode([Self].self, from: data)
        try validate(events)
        return events
    }

    static func validate(_ events: [Self]) throws {
        guard events.count <= 36_001 else { throw StudioError("Use at most 36,001 gaze snapshots.") }
        var prior = -1.0
        var controller = try GazeController(seed: 0)
        for event in events {
            guard (0...600).contains(event.time), event.time > prior else {
                throw StudioError("Gaze snapshots need increasing times in 0–600 seconds.")
            }
            try controller.set(event)
            prior = event.time
        }
    }
}

private extension SIMD3 where Scalar == Double {
    var xyz: face_xyz { face_xyz(x: x, y: y, z: z) }
}

/// Value-type live controller. Advance in chronological order with a fresh base pose.
public struct GazeController {
    private var state = face_gaze()
    public var attendedID: UInt32? { state.attended == 0 ? nil : state.attended }
    public var speed: Double { state.speed_deg_s }
    public init(seed: UInt32, settings: GazeSettings = .init()) throws {
        guard face_gaze_init(&state, seed, settings.native) == 1 else { throw StudioError("Invalid gaze settings.") }
    }
    public mutating func set(_ event: GazeSnapshot, age: Double = 0) throws {
        let head = event.head ?? HeadTransform()
        guard (0...600).contains(age), event.targets.count <= 8 else {
            throw StudioError("Use at most eight gaze targets per snapshot.")
        }
        var next = state
        let input = event.targets.map {
            face_target(id: $0.id, position: $0.position.xyz, velocity: $0.velocity.xyz, salience: $0.salience)
        }
        guard face_set_targets(&next, input, input.count) == 1,
              face_set_head_transform(&next, face_head_transform(position: head.position.xyz, rotation: head.rotation.xyz)) == 1
        else { throw StudioError("Invalid head transform, target ID, position, velocity or salience.") }
        next.age = age
        state = next
    }
    public mutating func step(seconds: Double, pose: inout [Float]) throws {
        guard pose.count == 61, face_gaze_step(&state, seconds, &pose) == 1 else {
            throw StudioError("Gaze requires 61 channels and a step of 0–1 seconds.")
        }
    }
}

extension GazeController: Sendable {}

/// Precompute only gaze overlays so seeks and draws can arrive in any order.
/// A stream extends the overlays as timing arrives. See `ReactionReplay`.
struct GazeReplay: Sendable {
    private(set) var frames: [[Float]?] = []
    /// Cache the scheduler's ID alongside each pose. Zero means authored idle.
    private var attended: [UInt32] = []
    private var clock = FaceFrameClock(durationMicroseconds:0)
    private let snapshots: [GazeSnapshot]
    private var controller: GazeController?
    private var index = 0, last = 0.0

    init(_ snapshots: [GazeSnapshot], seed: UInt32, settings: GazeSettings, duration: Int) throws {
        try self.init(snapshots, seed: seed, settings: settings)
        try extend(to: duration, final: true)
    }

    /// An empty replay for a line whose timing has not arrived yet.
    init(_ snapshots: [GazeSnapshot], seed: UInt32, settings: GazeSettings) throws {
        try GazeSnapshot.validate(snapshots)
        self.snapshots = snapshots
        // A single stationary forward cue without an explicit transform retains the
        // authored idle performance. Near targets still require eye convergence.
        let idle = snapshots.count == 1 && snapshots[0].time == 0 && snapshots[0].head == nil &&
            snapshots[0].targets.count == 1 && snapshots[0].targets.allSatisfy {
                $0.position.x == 0 && $0.position.y == 0 && $0.position.z >= 1 && $0.velocity == .zero
            }
        if !snapshots.isEmpty && !idle { controller = try GazeController(seed: seed, settings: settings) }
    }

    /// Add the samples up to `duration` microseconds. Only a final call adds the sample at
    /// a line end that lies between two ticks.
    mutating func extend(to duration: Int, final: Bool) throws {
        clock = FaceFrameClock(durationMicroseconds:duration)
        guard var controller else { return }
        defer { self.controller = controller }
        let count = 1 + (duration*60 + 999_999)/1_000_000
        while frames.count < count {
            let tick = Double(frames.count)/60
            guard final || tick <= clock.duration else { break }
            let t = min(tick, clock.duration)
            while index < snapshots.count && snapshots[index].time <= t { index += 1 }
            if index > 0 {
                let event = snapshots[index-1]
                try controller.set(event, age: t-event.time)
            }
            var values = [Float](repeating: 0, count: 61)
            try controller.step(seconds: t-last, pose: &values)
            frames.append(controller.attendedID == nil ? nil : values)
            attended.append(controller.attendedID ?? 0)
            last = t
        }
    }
    private func sampleIndex(at seconds: Double) -> Int? {
        guard !frames.isEmpty, seconds.isFinite, seconds >= 0 else { return nil }
        // A streaming prefix may not have the terminal key yet.
        return min(frames.count-1,clock.nearestFrame(to:seconds))
    }
    func attendedID(at seconds: Double) -> UInt32? {
        guard let i = sampleIndex(at:seconds), attended[i] != 0 else { return nil }
        return attended[i]
    }
    func apply(at seconds: Double, to pose: inout Pose) {
        guard let i = sampleIndex(at:seconds), let row = frames[i] else { return }
        for i in [8,9,20,21] { pose.values[i] = max(pose.values[i],row[i]) }
        for i in 10...17 { pose.values[i] = row[i] }
        for i in 52...60 { pose.values[i] = row[i] }
    }
}

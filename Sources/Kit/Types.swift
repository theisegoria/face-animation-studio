import Foundation
import simd

public struct StudioError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    /// The shared files use this for text that is not a literal, or is already translated.
    public init(verbatim message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Control: Sendable, Identifiable {
    public let key: String
    public let title: String
    public let range: ClosedRange<Double>
    public let initial: Double
    public let step: Double
    public var id: String { key }
    public init(_ key: String, _ title: String, _ range: ClosedRange<Double>, _ initial: Double, _ step: Double = 0.01) {
        self.key = key
        self.title = title
        self.range = range
        self.initial = initial
        self.step = step
    }
}

public struct Project: Codable, Sendable, Equatable {
    public let format: String
    public private(set) var version: Int
    public var gazeTargets: [GazeSnapshot]? { didSet { updateVersion() } }
    public var gazeSettings: GazeSettings? { didSet { updateVersion() } }
    public var reactionCues: [ReactionCue]? { didSet { updateVersion() } }
    public var reactionStyles: [String: ReactionStyle]? { didSet { updateVersion() } }
    public var emotionText: EmotionText? { didSet { updateVersion() } }
    public var emotionLexicons: [String:EmotionLexicon]? { didSet { updateVersion() } }
    private var requiredVersion: Int {
        if emotionText != nil || emotionLexicons != nil { return 3 }
        return gazeTargets == nil && gazeSettings == nil && reactionCues == nil && reactionStyles == nil ? 1 : 2
    }
    private mutating func updateVersion() {
        version = requiredVersion
    }
    public var name: String
    public var values: [String: Double]
    public var input: Data?
    public var inputName: String?
    public internal(set) var speechData: Data?
    public internal(set) var speechName: String?
    var features: [Prosody]?
    public var language: String?
    public var poseEdits: [String: [String: Double]]?
    public init() {
        format = Studio.identifier
        version = 1
        name = Studio.sample
        values = Dictionary(uniqueKeysWithValues: Engine.controls.map { ($0.key, $0.initial) })
    }

    public subscript(_ key: String) -> Double {
        get { values[key] ?? Engine.controls.first(where: { $0.key == key })?.initial ?? 0 }
        set { values[key] = newValue }
    }

    public static func read(_ data: Data) throws -> Project {
        let project = try HistoryTimeline.decodeDocument(Self.self, from: data, tool: Studio.cli)
        guard project.format == Studio.identifier,
              project.version == project.requiredVersion else {
            throw StudioError("This file is for another tool or project version.")
        }
        for control in Engine.controls where !control.range.contains(project[control.key]) {
            throw StudioError("Out of range: \(control.title)")
        }
        try project.emotionText?.validate()
        try FaceStyle(project: project).validate()
        try GazeSnapshot.validate(project.gazeTargets ?? [])
        if let cues = project.reactionCues {
            try ReactionCue.validateTimeline(cues, styles: project.reactionStyles ?? [:])
        }
        return project
    }

    public func encoded() throws -> Data {
        try emotionText?.validate()
        try FaceStyle(project:self).validate()
        try GazeSnapshot.validate(gazeTargets ?? [])
        try gazeSettings?.validate()
        if reactionCues != nil || reactionStyles != nil {
            try ReactionCue.validateTimeline(reactionCues ?? [], styles: reactionStyles ?? [:])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

public struct Vertex: Sendable {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    public var color: SIMD3<Float>
}

/// The immutable material bindings are reused for every pose of the same rig.
/// Each UV and each draw range addresses the expanded triangle vertex buffer.
public final class RigSurface: Sendable {
    public struct Part: Sendable {
        public let range: Range<Int>
        /// Embedded image bytes. The green channel of the roughness image carries roughness.
        public let baseColor, normal, roughness: Data?
        public let factor: SIMD4<Float>
        public let name: String
        public let blended: Bool
    }

    public let uv: [SIMD2<Float>]
    public let parts: [Part]

    init(uv: [SIMD2<Float>], parts: [Part]) {
        self.uv = uv
        self.parts = parts
    }
}

public struct Mesh: Sendable {
    public private(set) var vertices: [Vertex] = []
    public private(set) var surface: RigSurface?
    public init() {}
    init(vertices: [Vertex], surface: RigSurface) {
        self.vertices = vertices
        self.surface = surface
    }

    public mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ color: SIMD3<Float>) {
        let n = simd_cross(b-a, c-a)
        let len = simd_length(n)
        guard len.isFinite, len > 0 else { return }
        // Appended procedural geometry has no UVs or material assignments.
        if surface != nil { surface = nil }
        let normal = n / len
        vertices.append(Vertex(position: a, normal: normal, color: color))
        vertices.append(Vertex(position: b, normal: normal, color: color))
        vertices.append(Vertex(position: c, normal: normal, color: color))
    }

    public mutating func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ color: SIMD3<Float>, width: Float = 0.012) {
        let dir = b - a
        guard simd_length_squared(dir) > 1e-15 else { return }
        let axis = simd_normalize(dir)
        let u = simd_normalize(simd_cross(axis, abs(axis.y) < 0.9 ? SIMD3(0,1,0) : SIMD3(1,0,0))) * (width / 2)
        let v = simd_cross(axis, u)
        let ring = [u,v,-u,-v,u]
        for i in 0..<4 {
            let p = ring[i], q = ring[i+1]
            triangle(a+p,b+p,b+q,color)
            triangle(a+p,b+q,a+q,color)
        }
    }

    public mutating func sphere(_ center: SIMD3<Float>, radius: Float, color: SIMD3<Float>) {
        func point(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let x = Float(i) * .pi / 6, y = Float(j) * .pi / 8 - .pi / 2
            return center + SIMD3(cos(y)*cos(x),sin(y),cos(y)*sin(x)) * radius
        }
        for j in 0..<8 {
            for i in 0..<12 {
                let a = point(i,j), b = point(i+1,j), c = point(i+1,j+1), d = point(i,j+1)
                if j > 0 { triangle(a,b,c,color) }
                if j < 7 { triangle(a,c,d,color) }
            }
        }
    }

    public mutating func box(_ center: SIMD3<Float>, size: SIMD3<Float>, color: SIMD3<Float>) {
        let h = size * 0.5
        var corners: [SIMD3<Float>] = []
        for i in 0..<8 {
            let sign = SIMD3<Float>(i & 1 == 0 ? -1:1, i & 2 == 0 ? -1:1, i & 4 == 0 ? -1:1)
            corners.append(center + sign * h)
        }
        for (a,b,c,d) in [(0,1,3,2),(4,6,7,5),(0,4,5,1),(2,3,7,6),(0,2,6,4),(1,5,7,3)] {
            triangle(corners[a], corners[b], corners[c], color)
            triangle(corners[c], corners[d], corners[a], color)
        }
    }
}

public struct Preview: Sendable {
    public let mesh: Mesh
    public let metrics: [(String,String)]
    public let curves: [[Float]]
    public let labels: [String]
    public let duration: Double
    public init(mesh: Mesh, metrics: [(String,String)], curves: [[Float]] = [], labels: [String] = [], duration: Double = 4) {
        self.mesh = mesh
        self.metrics = metrics
        self.curves = curves
        self.labels = labels
        self.duration = duration
    }
}

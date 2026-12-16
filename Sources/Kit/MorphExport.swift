import Foundation
import simd

private struct Geometry {
    var data = Data()
    var views = [[String: Any]]()
    var accessors = [[String: Any]]()

    mutating func append(_ floats: [Float], width: Int, position: Bool = false) -> Int {
        let index = views.count
        views.append(["buffer": 0, "byteOffset": data.count, "byteLength": floats.count * 4])
        floats.withUnsafeBytes { data.append(contentsOf: $0) }
        var accessor: [String: Any] = [
            "bufferView": index, "componentType": 5126, "count": floats.count / width,
            "type": width == 1 ? "SCALAR" : "VEC\(width)"
        ]
        if position {
            var low = Array(repeating: Float.infinity, count: width)
            var high = Array(repeating: -Float.infinity, count: width)
            for (i, value) in floats.enumerated() {
                low[i % width] = min(low[i % width], value)
                high[i % width] = max(high[i % width], value)
            }
            accessor["min"] = low
            accessor["max"] = high
        }
        accessors.append(accessor)
        return index
    }

    mutating func append(_ points: [Point], position: Bool) -> Int {
        append(points.flatMap { [$0.x,$0.y,$0.z] }, width: 3, position: position)
    }
}

extension Track {
    func gltf() throws -> Data {
        var geometry = Geometry()
        let base = Mask(Pose())
        let positions = geometry.append(base.points, position: true)
        let colors = geometry.append(base.colors, position: false)
        var targets = [[String: Int]]()
        for shape in Shape.allCases {
            var pose = Pose()
            pose[shape] = 1
            let target = Mask(pose)
            guard target.points.count == base.points.count else { throw StudioError("Morph topology changed.") }
            let deltas = zip(target.points, base.points).map { $0 - $1 }
            targets.append(["POSITION": geometry.append(deltas, position: true)])
        }
        // Times must increase strictly even when a sub-frame endpoint rounds to the same Float32 time.
        var indices = [Int](), times = [Float]()
        for i in frames.indices {
            let stamp = Float(time(i))
            if times.last == stamp { indices[indices.count - 1] = i }
            else { indices.append(i); times.append(stamp) }
        }
        let input = geometry.append(times, width: 1, position: true)
        let weights = geometry.append(indices.flatMap { Array(frames[$0].prefix(52)) }, width: 1)
        var rotations = [Float]()
        for i in indices {
            let q = Engine.orientation(Pose(values: frames[i])).vector
            rotations.append(contentsOf: [q.x, q.y, q.z, q.w])
        }
        let rotation = geometry.append(rotations, width: 4)
        let primitive: [String: Any] = ["attributes": ["POSITION": positions, "COLOR_0": colors],
                                         "targets": targets, "material": 0]
        let mesh: [String: Any] = ["primitives": [primitive], "weights": Array(repeating: 0, count: 52),
                                   "extras": ["targetNames": Array(channels.prefix(52))]]
        let samplers: [[String: Any]] = [weights, rotation].map { ["input": input, "output": $0, "interpolation": "LINEAR"] }
        let paths: [[String: Any]] = [["sampler": 0, "target": ["node": 0, "path": "weights"]],
                                       ["sampler": 1, "target": ["node": 0, "path": "rotation"]]]
        let document: [String: Any] = [
            "asset": ["version": "2.0", "generator": "Face Animation Studio"],
            "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["name": "Mask", "mesh": 0]],
            "meshes": [mesh], "materials": [["doubleSided": true, "pbrMetallicRoughness": ["metallicFactor": 0]]],
            "animations": [["samplers": samplers, "channels": paths, "name": emotion]],
            "buffers": [["byteLength": geometry.data.count,
                         "uri": "data:application/octet-stream;base64," + geometry.data.base64EncodedString()]],
            "bufferViews": geometry.views, "accessors": geometry.accessors
        ]
        return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys,.withoutEscapingSlashes])
    }
}

extension FaceRig {
    /// Append an independent animation and buffer. The original accessors,
    /// materials, target order and existing animations retain their indices.
    func animated(_ track: Track) throws -> Data {
        _ = try track.encoded()
        guard var root = try JSONSerialization.jsonObject(with:sourceJSON) as? [String:Any],
              var buffers = root["buffers"] as? [[String:Any]], !buffers.isEmpty,
              var views = root["bufferViews"] as? [[String:Any]],
              var accessors = root["accessors"] as? [[String:Any]] else { throw RigFile.malformed }
        var clips = [[String:Any]]()
        if let previous = root["animations"] {
            guard let existing = previous as? [[String:Any]] else { throw RigFile.malformed }
            clips = existing
        }
        let prefix = "data:application/octet-stream;base64,"
        if let embeddedBIN { buffers[0]["uri"] = prefix+embeddedBIN.base64EncodedString() }
        var times = [Float](), indices = [Int]()
        for i in track.frames.indices {
            let timestamp = Float(track.time(i))
            if times.last == timestamp { indices[indices.count-1] = i }
            else { indices.append(i); times.append(timestamp) }
        }
        var values = [Float](), rotations = [Float]()
        values.reserveCapacity(indices.count*defaults.count)
        rotations.reserveCapacity(indices.count*4)
        var last: SIMD4<Float>?
        for i in indices {
            if i.isMultiple(of:128) { try Task.checkCancellation() }
            let row = track.frames[i]
            values += weights(row)
            var q = clipRotation(Pose(values:row)).vector
            if let last,simd_dot(last,q)<0 { q = -q }
            rotations += [q.x,q.y,q.z,q.w]
            last = q
        }
        var additions = Geometry()
        let time = accessors.count+additions.append(times,width:1,position:true)
        let weight = accessors.count+additions.append(values,width:1)
        let rotation = accessors.count+additions.append(rotations,width:4)
        for (i,var accessor) in additions.accessors.enumerated() {
            accessor["bufferView"] = views.count+i
            accessors.append(accessor)
        }
        for var view in additions.views {
            view["buffer"] = buffers.count
            views.append(view)
        }
        buffers.append(["byteLength":additions.data.count,"uri":prefix+additions.data.base64EncodedString()])
        let samplers: [[String:Any]] = [weight,rotation].map { ["input":time,"output":$0,"interpolation":"LINEAR"] }
        let channels: [[String:Any]] = [
            ["sampler":0,"target":["node":summary.node,"path":"weights"]],
            ["sampler":1,"target":["node":summary.headJoint ?? summary.node,"path":"rotation"]]
        ]
        clips.append(["name":"Face · "+track.emotion,"samplers":samplers,"channels":channels])
        root["buffers"] = buffers
        root["bufferViews"] = views
        root["accessors"] = accessors
        root["animations"] = clips
        return try JSONSerialization.data(withJSONObject:root,options:[.sortedKeys,.withoutEscapingSlashes])
    }

    func export(_ track: Track,to url: URL) throws {
        guard url.pathExtension.lowercased() == "gltf" else { throw StudioError("Choose a new .gltf file for the animated rig.") }
        try animated(track).write(to:url,options:.withoutOverwriting)
    }

    public func export(_ project: Project,to url: URL) throws {
        try export(Track(Performer(project)),to:url)
    }

    func inspection() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return String(decoding:try encoder.encode(summary),as:UTF8.self)
    }
}

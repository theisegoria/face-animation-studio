import Foundation
import simd
import simd

/// Bounded reader for embedded glTF 2.0 data. Never resolve a URL in a rig.
/// Keep the original JSON for round-trip export, including unrelated nodes.
struct RigFile {
    static let limit = 64 << 20
    struct Asset: Decodable { let version: String }
    struct Buffer: Decodable { let byteLength: Int; let uri: String? }
    struct Image: Decodable { let uri, mimeType: String?; let bufferView: Int? }
    struct Texture: Decodable { let source: Int? }
    struct TextureInfo: Decodable {
        let index: Int
        let texCoord: Int?
        struct Extensions: Decodable {
            struct Transform: Decodable {}
            let KHR_texture_transform: Transform?
        }
        let extensions: Extensions?
    }
    struct View: Decodable {
        let buffer, byteLength: Int
        let byteOffset, byteStride: Int?
    }
    struct Sparse: Decodable {
        struct Keys: Decodable { let bufferView, componentType: Int; let byteOffset: Int? }
        struct Values: Decodable { let bufferView: Int; let byteOffset: Int? }
        let count: Int
        let indices: Keys
        let values: Values
    }
    struct Accessor: Decodable {
        let bufferView, byteOffset: Int?
        let componentType, count: Int
        let type: String
        let normalized: Bool?
        let sparse: Sparse?
    }
    struct Primitive: Decodable {
        let attributes: [String:Int]
        let indices, mode, material: Int?
        let targets: [[String:Int]]?
    }
    struct Model: Decodable {
        struct Extras: Decodable { let targetNames: [String]? }
        let extras: Extras?
        let primitives: [Primitive]
        let weights: [Float]?
    }
    struct Material: Decodable {
        struct PBR: Decodable {
            let baseColorFactor: [Float]?
            let baseColorTexture, metallicRoughnessTexture: TextureInfo?
        }
        let pbrMetallicRoughness: PBR?
        let normalTexture: TextureInfo?
        let name, alphaMode: String?
    }
    struct Node: Decodable {
        let name: String?
        let mesh, skin: Int?
        let children: [Int]?
        let rotation, translation, scale, matrix, weights: [Float]?
    }
    struct Skin: Decodable {
        let joints: [Int]
        let skeleton, inverseBindMatrices: Int?
    }
    struct Scene: Decodable { let nodes: [Int]? }
    struct Document: Decodable {
        let asset: Asset
        let buffers: [Buffer]
        let images: [Image]?
        let textures: [Texture]?
        let bufferViews: [View]
        let accessors: [Accessor]
        let nodes: [Node]
        let skins: [Skin]?
        let scene: Int?
        let scenes: [Scene]
        let meshes: [Model]
        let materials: [Material]?
        let extensionsRequired: [String]?
    }

    let file: Document
    let buffers: [Data]
    let json: Data
    static var malformed: StudioError { StudioError("Invalid or unsupported glTF rig data.") }

    init(_ data: Data) throws {
        guard !data.isEmpty, data.count <= Self.limit else { throw StudioError("Use a rig of at most 64 MiB.") }
        let source = Data(data)
        var json = source, bin: Data?
        if source.starts(with:"glTF".utf8) {
            func word(_ offset: Int) -> Int {
                source.withUnsafeBytes { Int(UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:offset,as:UInt32.self))) }
            }
            guard source.count >= 28,word(4) == 2,word(8) == source.count,
                  word(16) == 0x4e4f534a else { throw Self.malformed }
            let stop = 20+word(12)
            guard stop.isMultiple(of:4),stop+8 <= source.count,word(stop+4) == 0x004e4942,
                  word(stop).isMultiple(of:4),stop+8+word(stop) == source.count else { throw Self.malformed }
            json = source.subdata(in:20..<stop)
            bin = source.subdata(in:stop+8..<source.count)
        }
        let root: Document
        do { root = try JSONDecoder().decode(Document.self,from:json) }
        catch { throw Self.malformed }
        guard root.asset.version == "2.0",root.extensionsRequired?.isEmpty != false,
              (1...128).contains(root.buffers.count),root.nodes.count <= 4096,
              root.bufferViews.count <= 65536,root.accessors.count <= 65536 else { throw Self.malformed }
        var blocks = [Data]()
        for (i,b) in root.buffers.enumerated() {
            guard (1...Self.limit).contains(b.byteLength) else { throw Self.malformed }
            if i == 0,let bin {
                guard b.uri == nil,bin.count >= b.byteLength,bin.count-b.byteLength < 4 else { throw Self.malformed }
                blocks.append(bin.prefix(b.byteLength))
            } else {
                guard let uri = b.uri,let comma = uri.firstIndex(of:","),
                      ["data:application/octet-stream;base64","data:application/gltf-buffer;base64"].contains(String(uri[..<comma]))
                else { throw StudioError("Embed all buffers and images in the rig.") }
                guard let bytes = Data(base64Encoded:String(uri[uri.index(after:comma)...])),
                      bytes.count == b.byteLength else { throw Self.malformed }
                blocks.append(bytes)
            }
        }
        for view in root.bufferViews {
            let offset = view.byteOffset ?? 0
            guard blocks.indices.contains(view.buffer),offset >= 0,view.byteLength > 0,
                  view.byteLength <= blocks[view.buffer].count,
                  offset <= blocks[view.buffer].count-view.byteLength else { throw Self.malformed }
            if let s = view.byteStride,(!(4...252).contains(s) || !s.isMultiple(of:4)) { throw Self.malformed }
        }
        for image in root.images ?? [] {
            if let uri = image.uri {
                guard image.bufferView == nil,uri.hasPrefix("data:image/"),uri.contains(";base64,") else {
                    throw StudioError("Embed all buffers and images in the rig.")
                }
            } else if !root.bufferViews.indices.contains(image.bufferView ?? -1) { throw Self.malformed }
        }
        file = root
        buffers = blocks
        self.json = json
    }

    /// Bound the aggregate too. A small file may alias one large buffer range
    /// through many distinct image records. Shared image indices cost once.
    struct ImageCache {
        private var bytes = [Int:Data]()
        private var remaining = RigFile.limit

        mutating func resolve(_ binding: TextureInfo?, in rig: RigFile, hasUV: Bool) throws -> Data? {
            guard let binding else { return nil }
            guard let textures = rig.file.textures, textures.indices.contains(binding.index),
                  (binding.texCoord ?? 0) >= 0 else { throw RigFile.malformed }
            // Some optional extensions supply an alternative texture source.
            guard let id = textures[binding.index].source else { return nil }
            guard let images = rig.file.images, images.indices.contains(id) else { throw RigFile.malformed }
            guard hasUV, (binding.texCoord ?? 0) == 0,
                  binding.extensions?.KHR_texture_transform == nil else { return nil }
            if let cached = bytes[id] { return cached }
            let image = images[id]
            let data: Data
            if let index = image.bufferView {
                if let type = image.mimeType, type != "image/jpeg" && type != "image/png" { return nil }
                let view = rig.file.bufferViews[index] // Bounds checked at file load.
                guard view.byteStride == nil, view.byteLength <= remaining else { throw RigFile.malformed }
                let start = view.byteOffset ?? 0
                data = rig.buffers[view.buffer].subdata(in:start..<(start+view.byteLength))
            } else if let uri = image.uri, let comma = uri.firstIndex(of:",") {
                let prefix = uri[..<comma]
                guard prefix == "data:image/png;base64" || prefix == "data:image/jpeg;base64" else { return nil }
                guard let decoded = Data(base64Encoded:String(uri[uri.index(after:comma)...])),
                      !decoded.isEmpty, decoded.count <= remaining else { throw RigFile.malformed }
                data = decoded
            } else { throw RigFile.malformed }
            remaining -= data.count
            bytes[id] = data
            return data
        }
    }

    /// Read little-endian raw components with explicit bounds checks before
    /// any pointer arithmetic. Accessor offsets and strides are in bytes.
    private func rows(_ id: Int,offset: Int,count: Int,width: Int,component: Int,
                      interleaved: Bool) throws -> [UInt32] {
        guard file.bufferViews.indices.contains(id), (1...600_000).contains(count),
              offset >= 0,[1,2,3,4,16].contains(width) else { throw Self.malformed }
        let view = file.bufferViews[id]
        let bytes: Int
        switch component {
        case 5121: bytes = 1
        case 5123: bytes = 2
        case 5125,5126: bytes = 4
        default: throw Self.malformed
        }
        let row = bytes*width, stride = view.byteStride ?? row
        guard interleaved || view.byteStride == nil,stride >= row,offset <= view.byteLength,
              (count-1)*stride+row <= view.byteLength-offset,offset.isMultiple(of:bytes) else { throw Self.malformed }
        let start = (view.byteOffset ?? 0)+offset
        guard start.isMultiple(of:bytes) else { throw Self.malformed }
        return buffers[view.buffer].withUnsafeBytes { raw in
            var values = [UInt32]()
            values.reserveCapacity(count*width)
            for i in 0..<count {
                for k in 0..<width {
                    let at = start+i*stride+k*bytes
                    if bytes == 1 { values.append(UInt32(raw[at])) }
                    else if bytes == 2 { values.append(UInt32(UInt16(littleEndian:raw.loadUnaligned(fromByteOffset:at,as:UInt16.self)))) }
                    else { values.append(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:at,as:UInt32.self))) }
                }
            }
            return values
        }
    }

    private func components(_ a: Accessor,width: Int) throws -> [UInt32] {
        let offset = a.byteOffset ?? 0
        var values: [UInt32]
        if let view = a.bufferView {
            values = try rows(view,offset:offset,count:a.count,width:width,component:a.componentType,interleaved:(2...4).contains(width))
        } else {
            guard offset == 0 else { throw Self.malformed }
            values = [UInt32](repeating:0,count:a.count*width)
        }
        if let sparse = a.sparse {
            let key = sparse.indices
            guard (1...a.count).contains(sparse.count),[5121,5123,5125].contains(key.componentType) else {
                throw Self.malformed
            }
            let indices = try rows(key.bufferView,offset:key.byteOffset ?? 0,count:sparse.count,
                                   width:1,component:key.componentType,interleaved:false)
            let patch = try rows(sparse.values.bufferView,offset:sparse.values.byteOffset ?? 0,
                                 count:sparse.count,width:width,component:a.componentType,interleaved:false)
            var last = -1
            for (i,v) in indices.enumerated() {
                let j = Int(v)
                guard j > last,j < a.count else { throw Self.malformed }
                for k in 0..<width { values[j*width+k] = patch[i*width+k] }
                last = j
            }
        }
        return values
    }

    func points(_ id: Int,count: Int? = nil,color: Bool = false) throws -> [Point] {
        guard file.accessors.indices.contains(id) else { throw Self.malformed }
        let a = file.accessors[id]
        guard (1...120_000).contains(a.count),count == nil || count == a.count,
              a.type == "VEC3" || (color && a.type == "VEC4") else { throw Self.malformed }
        let width = a.type == "VEC4" ? 4:3
        let floats = a.componentType == 5126
        guard floats ? a.normalized != true : (color && a.normalized == true && [5121,5123].contains(a.componentType))
        else { throw Self.malformed }
        let raw = try components(a,width:width)
        func value(_ i: Int) -> Float {
            floats ? Float(bitPattern:raw[i]) : Float(raw[i])/(a.componentType == 5121 ? 255:65535)
        }
        var values = [Point]()
        values.reserveCapacity(a.count)
        for i in stride(from:0,to:raw.count,by:width) {
            let v = Point(value(i),value(i+1),value(i+2))
            guard v.x.isFinite,v.y.isFinite,v.z.isFinite,abs(v).max() <= 1e5,
                  !color || (v.min() >= 0 && v.max() <= 1) else { throw Self.malformed }
            values.append(v)
        }
        return values
    }

    func texcoords(_ id: Int, count: Int) throws -> [SIMD2<Float>] {
        guard file.accessors.indices.contains(id) else { throw Self.malformed }
        let a = file.accessors[id]
        let floats = a.componentType == 5126
        guard a.type == "VEC2", (1...120_000).contains(a.count), a.count == count,
              floats ? a.normalized != true : (a.normalized == true && [5121,5123].contains(a.componentType))
        else { throw Self.malformed }
        let raw = try components(a,width:2)
        func value(_ i: Int) -> Float {
            floats ? Float(bitPattern:raw[i]) : Float(raw[i])/(a.componentType == 5121 ? 255:65535)
        }
        return try stride(from:0,to:raw.count,by:2).map { i in
            let uv = SIMD2(value(i),value(i+1))
            guard uv.x.isFinite, uv.y.isFinite, abs(uv).max() <= 1e5 else { throw Self.malformed }
            return uv
        }
    }

    func inverseBinds(_ index: Int?, joints: Int) throws -> [simd_float4x4] {
        guard (1...256).contains(joints) else { throw Self.malformed }
        guard let index else { return Array(repeating:matrix_identity_float4x4,count:joints) }
        guard file.accessors.indices.contains(index) else { throw Self.malformed }
        let a = file.accessors[index]
        guard a.type == "MAT4", a.componentType == 5126, a.normalized != true,
              (joints...4096).contains(a.count) else { throw Self.malformed }
        let raw = try components(a,width:16).map(Float.init(bitPattern:))
        guard raw.allSatisfy(\.isFinite) else { throw Self.malformed }
        func column(_ i: Int) -> SIMD4<Float> { SIMD4(raw[i],raw[i+1],raw[i+2],raw[i+3]) }
        return try stride(from:0,to:16*joints,by:16).map { i in
            guard raw[i+3] == 0,raw[i+7] == 0,raw[i+11] == 0,raw[i+15] == 1 else { throw Self.malformed }
            return simd_float4x4(columns:(column(i),column(i+4),column(i+8),column(i+12)))
        }
    }

    func influences(_ attributes: [String:Int], count: Int, joints: Int) throws -> [RigSkin.Influence] {
        guard (1...120_000).contains(count), (1...256).contains(joints),
              let j = attributes["JOINTS_0"], let w = attributes["WEIGHTS_0"],
              file.accessors.indices.contains(j), file.accessors.indices.contains(w),
              !attributes.keys.contains(where: {
                  ($0.hasPrefix("JOINTS_") && $0 != "JOINTS_0") || ($0.hasPrefix("WEIGHTS_") && $0 != "WEIGHTS_0")
              }) else { throw StudioError("Use one set of joint indices and weights per facial primitive.") }
        let joint = file.accessors[j], weight = file.accessors[w]
        let floats = weight.componentType == 5126
        guard joint.type == "VEC4", weight.type == "VEC4", joint.count == count, weight.count == count,
              [5121,5123].contains(joint.componentType), joint.normalized != true,
              floats ? weight.normalized != true : (weight.normalized == true && [5121,5123].contains(weight.componentType))
        else { throw Self.malformed }
        let ids = try components(joint,width:4), values = try components(weight,width:4)
        let unit: Float = weight.componentType == 5121 ? 255 : 65535
        return try stride(from:0,to:ids.count,by:4).map { start in
            var indices = SIMD4<UInt8>.zero, weights = SIMD4<Float>.zero
            for k in 0..<4 {
                let id = ids[start+k], bits = values[start+k]
                let value = floats ? Float(bitPattern:bits) : Float(bits)/unit
                guard id < joints,(0...1).contains(value) else { throw Self.malformed }
                indices[k] = UInt8(id)
                weights[k] = value
                for previous in 0..<k where value > 0 && weights[previous] > 0 && indices[previous] == indices[k] {
                    throw Self.malformed
                }
            }
            let sum = weights.sum()
            guard abs(sum-1) < (floats ? 0.0002 : 0.000001) else { throw Self.malformed }
            return RigSkin.Influence(joints:indices,weights:weights/sum)
        }
    }

    func triangles(_ index: Int?,vertices: Int) throws -> [Int] {
        guard let index else {
            guard vertices.isMultiple(of:3) else { throw Self.malformed }
            return Array(0..<vertices)
        }
        guard file.accessors.indices.contains(index) else { throw Self.malformed }
        let a = file.accessors[index]
        guard (3...600_000).contains(a.count),a.count.isMultiple(of:3),a.type == "SCALAR",
              [5121,5123,5125].contains(a.componentType),a.normalized != true else { throw Self.malformed }
        let indices = try components(a,width:1)
        guard indices.allSatisfy({ $0 < vertices }) else { throw Self.malformed }
        return indices.map { Int($0) }
    }
}

import Foundation
import simd

/// One session's immutable, local rig. No source path or rig bytes enter
/// Project, FaceStyle, FTRK or Studio Link.
public final class FaceRig: Sendable, Equatable {
    public static func == (lhs: FaceRig,rhs: FaceRig) -> Bool { lhs === rhs }

    public struct Summary: Encodable, Sendable {
        public let node, vertices, triangles, primitives: Int
        /// The animated joint for skinned rigs. Otherwise rotate the mesh node.
        public let headJoint: Int?
        public let targetNames: [String]
        /// Indexed in FTRK order, values are indices into targetNames.
        public let slots: [Int]
    }

    public let summary: Summary
    let sourceJSON: Data
    let embeddedBIN: Data?
    let defaults: [Float]
    let restRotation: simd_quatf
    private let scale, translation, center: Point
    private let parent: simd_float4x4
    private let zoom: Float
    private let base: [Point]
    private let samples: [[(Int,Point)]]
    private let indices: [Int]
    private let colors: [Point]
    private let surface: RigSurface?
    private let vertexColors: [Point]
    private let normalGroups: [Int]
    private let skin: RigSkin?
    private let contact: S11Contact?

    public var supportsS11Contact: Bool { contact != nil }
    public var supportsLipContact: Bool { supportsS11Contact }

    func contactCalibration() throws -> S11Contact {
        guard let contact else { throw StudioError("Use the bundled S11.glb to fit lips or blinks.") }
        return contact
    }

    public convenience init(contentsOf url: URL) throws {
        guard url.isFileURL else { throw RigFile.malformed }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard info.isRegularFile == true,let size = info.fileSize,size > 0,size <= RigFile.limit else {
            throw StudioError("Use a rig of at most 64 MiB.")
        }
        try self.init(data:Data(contentsOf:url))
    }

    public init(data: Data) throws {
        let input = try RigFile(data), file = input.file
        let channels = FaceStyle.channels
        let scene = file.scene ?? 0
        guard file.scenes.indices.contains(scene),let roots = file.scenes[scene].nodes else { throw RigFile.malformed }
        struct Transform {
            let rotation: simd_quatf
            let translation,scale: Point
            var matrix: simd_float4x4 {
                var m = simd_float4x4(rotation)
                m.columns.0 *= scale.x
                m.columns.1 *= scale.y
                m.columns.2 *= scale.z
                m.columns.3 = SIMD4(translation,1)
                return m
            }
        }
        func transform(_ node: RigFile.Node) throws -> Transform {
            let t = node.translation ?? [0,0,0], s = node.scale ?? [1,1,1]
            let q = node.rotation ?? [0,0,0,1]
            guard t.count == 3,s.count == 3,q.count == 4,
                  (t+s+q).allSatisfy({ $0.isFinite && abs($0) <= 1e5 }),
                  s.allSatisfy({ abs($0) > 1e-8 }) else { throw RigFile.malformed }
            let r = simd_quatf(vector:SIMD4(q[0],q[1],q[2],q[3]))
            guard abs(simd_length(r.vector)-1) < 0.001 else { throw RigFile.malformed }
            return Transform(rotation:simd_normalize(r),translation:Point(t[0],t[1],t[2]),scale:Point(s[0],s[1],s[2]))
        }
        var pending = roots.map { ($0,-1) }
        var order = [Int](), parents = [Int](repeating:-1,count:file.nodes.count)
        var localTransforms = [simd_float4x4](repeating:matrix_identity_float4x4,count:file.nodes.count)
        var worldTransforms = localTransforms
        var seen = Set<Int>(), candidates = [(Int,simd_float4x4)]()
        while let (id,parentID) = pending.popLast() {
            guard file.nodes.indices.contains(id),seen.insert(id).inserted else { throw RigFile.malformed }
            let ancestor = parentID < 0 ? matrix_identity_float4x4 : worldTransforms[parentID]
            order.append(id)
            parents[id] = parentID
            let node = file.nodes[id]
            if let i = node.mesh {
                guard file.meshes.indices.contains(i) else { throw RigFile.malformed }
                if let names = file.meshes[i].extras?.targetNames,names.count <= 128,
                   Set(channels).isSubset(of:Set(names)) { candidates.append((id,ancestor)) }
            }
            let local: simd_float4x4
            if let m = node.matrix {
                guard node.rotation == nil,node.scale == nil,node.translation == nil,m.count == 16,
                      m.allSatisfy(\.isFinite),m[3]==0,m[7]==0,m[11]==0,m[15]==1 else { throw RigFile.malformed }
                func column(_ i: Int) -> SIMD4<Float> { SIMD4(m[i],m[i+1],m[i+2],m[i+3]) }
                local = simd_float4x4(columns:(column(0),column(4),column(8),column(12)))
            } else {
                local = try transform(node).matrix
            }
            localTransforms[id] = local
            worldTransforms[id] = ancestor*local
            if let children = node.children {
                guard pending.count+children.count <= file.nodes.count else { throw RigFile.malformed }
                pending += children.map { ($0,id) }
            }
        }
        guard candidates.count == 1,let (id,ancestor) = candidates.first,
              let modelID = file.nodes[id].mesh else {
            throw StudioError("Use one visible mesh with all 52 facial target names.")
        }
        let node = file.nodes[id], model = file.meshes[modelID]
        guard node.matrix == nil else {
            throw StudioError("Use a facial mesh with separate translation, rotation and scale.")
        }
        var binding = try node.skin.map { index in
            try RigSkin(input:input,index:index,mesh:id,order:order,parents:parents,local:localTransforms,world:worldTransforms)
        }
        guard let names = model.extras?.targetNames,Set(names).count == names.count,
              names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 && !$0.utf8.contains(0) }),
              (1...64).contains(model.primitives.count) else { throw RigFile.malformed }
        let slots = try channels.map { key in
            guard let slot = names.firstIndex(of:key) else { throw RigFile.malformed }
            return slot
        }
        let initial = node.weights ?? model.weights ?? Array(repeating:0,count:names.count)
        guard initial.count == names.count,initial.allSatisfy({ $0.isFinite && abs($0)<=100 }) else { throw RigFile.malformed }
        let trs = try transform(node)
        let rest = try transform(file.nodes[binding?.head ?? id]).rotation
        var base = [Point](), indices = [Int](), colors = [Point]()
        var samples = [[(Int,Point)]](repeating:[],count:names.count)
        var parts = [RigSurface.Part](), images = RigFile.ImageCache()
        for primitive in model.primitives {
            try Task.checkCancellation()
            guard (primitive.mode ?? 4) == 4,let position = primitive.attributes["POSITION"],
                  let targets = primitive.targets,targets.count == names.count else { throw RigFile.malformed }
            let offset = base.count
            let xyz = try input.points(position)
            guard (offset+xyz.count)*names.count <= 4_000_000 else {
                throw StudioError("Reduce the number of vertices or morph targets.")
            }
            let triangles = try input.triangles(primitive.indices,vertices:xyz.count)
            guard indices.count+triangles.count <= 600_000 else { throw RigFile.malformed }
            try binding?.append(primitive,vertices:xyz.count,input:input)
            var tint = Point(repeating:0.75)
            var material: RigFile.Material?
            var factor = SIMD4<Float>(repeating:1)
            if let id = primitive.material {
                guard let materials = file.materials,materials.indices.contains(id) else { throw RigFile.malformed }
                material = materials[id]
                if let rgba = material?.pbrMetallicRoughness?.baseColorFactor {
                    guard rgba.count == 4,rgba.allSatisfy({ (0...1).contains($0) }) else { throw RigFile.malformed }
                    tint = Point(rgba[0],rgba[1],rgba[2])
                    factor = SIMD4(tint,rgba[3])
                }
            }
            let pbr = material?.pbrMetallicRoughness
            let hasUV = primitive.attributes["TEXCOORD_0"] != nil
            let range = indices.count..<(indices.count+triangles.count)
            parts.append(try RigSurface.Part(range:range,
                baseColor:images.resolve(pbr?.baseColorTexture,in:input,hasUV:hasUV),
                normal:images.resolve(material?.normalTexture,in:input,hasUV:hasUV),
                roughness:images.resolve(pbr?.metallicRoughnessTexture,in:input,hasUV:hasUV),
                factor:factor,name:material?.name ?? "",blended:material?.alphaMode == "BLEND"))
            let painted = try primitive.attributes["COLOR_0"].map { try input.points($0,count:xyz.count,color:true) }
            for i in stride(from:0,to:triangles.count,by:3) {
                let a = triangles[i], b = triangles[i+1], c = triangles[i+2]
                if let painted { colors.append(tint*(painted[a]+painted[b]+painted[c])/3) }
                else { colors.append(tint) }
            }
            indices += triangles.map { $0+offset }
            base += xyz
            for (slot,target) in targets.enumerated() {
                try Task.checkCancellation()
                guard let accessor = target["POSITION"] else {
                    throw StudioError("Every facial morph needs a POSITION accessor.")
                }
                let deltas = try input.points(accessor,count:xyz.count)
                for i in deltas.indices where deltas[i] != .zero { samples[slot].append((offset+i,deltas[i])) }
            }
        }
        if parts.contains(where:{ $0.baseColor != nil || $0.normal != nil || $0.roughness != nil }) {
            // Build attributes once. Matching authored normals across a UV seam
            // share a smooth normal, while hard edges and parts stay separate.
            struct Seam: Hashable { let point, normal: Point }
            var uv = [SIMD2<Float>]()
            var painted = [Point]()
            var groups = [Int]()
            uv.reserveCapacity(indices.count)
            painted.reserveCapacity(base.count)
            groups.reserveCapacity(base.count)
            for (primitive,part) in zip(model.primitives,parts) {
                try Task.checkCancellation()
                guard let position = primitive.attributes["POSITION"] else { throw RigFile.malformed }
                let count = file.accessors[position].count
                let offset = groups.count
                if let id = primitive.attributes["TEXCOORD_0"] {
                    let coords = try input.texcoords(id,count:count)
                    for index in indices[part.range] { uv.append(coords[index-offset]) }
                } else { uv += repeatElement(.zero,count:part.range.count) }
                if let id = primitive.attributes["COLOR_0"] {
                    painted += try input.points(id,count:count,color:true)
                } else { painted += repeatElement(Point(repeating:1),count:count) }
                if let id = primitive.attributes["NORMAL"] {
                    let normals = try input.points(id,count:count)
                    var unique = [Seam:Int]()
                    for i in 0..<count {
                        let key = Seam(point:base[offset+i],normal:normals[i])
                        if let match = unique[key] { groups.append(match) }
                        else { unique[key] = offset+i; groups.append(offset+i) }
                    }
                } else { groups += offset..<(offset+count) }
            }
            surface = RigSurface(uv:uv,parts:parts)
            vertexColors = painted
            normalGroups = groups
        } else {
            surface = nil
            vertexColors = []
            normalGroups = []
        }
        let world = ancestor*trs.matrix
        var lo = Point(repeating:.infinity),hi = Point(repeating:-.infinity)
        var positions = base
        if let binding { try binding.apply(to:&positions,rotation:rest) }
        for i in positions.indices {
            let q = binding == nil ? world*SIMD4(positions[i],1) : SIMD4(positions[i],1)
            let xyz = Point(q.x,q.y,q.z)
            guard q.x.isFinite,q.y.isFinite,q.z.isFinite,abs(xyz).max() < 1e8 else { throw RigFile.malformed }
            lo = simd_min(lo,xyz); hi = simd_max(hi,xyz)
            positions[i] = xyz
        }
        let extent = (hi-lo).max()
        let hasArea = stride(from:0,to:indices.count,by:3).contains { j in
            let a = positions[indices[j]], b = positions[indices[j+1]], c = positions[indices[j+2]]
            return simd_length_squared(simd_cross(b-a,c-a)) > 0
        }
        guard extent > 1e-7,hasArea else { throw StudioError("The rig has no visible surface.") }
        sourceJSON = input.json
        embeddedBIN = file.buffers[0].uri == nil ? input.buffers[0] : nil
        self.base = base; self.samples = samples; self.indices = indices; self.colors = colors
        defaults = initial
        parent = ancestor
        skin = binding
        contact = S11Contact(data:data,base:base,samples:samples,slots:slots)
        restRotation = rest; translation = trs.translation; scale = trs.scale
        center = (lo+hi)*0.5
        zoom = 1.8/extent
        summary = Summary(node:id,vertices:base.count,triangles:colors.count,primitives:model.primitives.count,
                          headJoint:binding?.head,targetNames:names,slots:slots)
    }

    func weights(_ pose: [Float]) -> [Float] {
        var result = defaults
        for (i,slot) in summary.slots.enumerated() { result[slot] = pose[i] }
        return result
    }

    /// Compose in double precision and round once at the glTF boundary.
    /// Float intermediates differed by an ulp between two local build modes.
    func clipRotation(_ pose: Pose) -> simd_quatf {
        let x = simd_quatd(angle:Double(pose.values[52]),axis:[1,0,0])
        let y = simd_quatd(angle:Double(pose.values[53]),axis:[0,1,0])
        let z = simd_quatd(angle:Double(pose.values[54]),axis:[0,0,1])
        let rest = simd_quatd(vector:SIMD4<Double>(restRotation.vector))
        let q = simd_normalize(rest*z*y*x)
        return simd_quatf(vector:SIMD4<Float>(q.vector))
    }

    func posed(_ pose: Pose) throws -> [Point] {
        var result = base
        for (slot,w) in weights(pose.values).enumerated() where w != 0 {
            try Task.checkCancellation()
            for (i,d) in samples[slot] { result[i] += d*w }
        }
        let orientation = clipRotation(pose)
        if let skin {
            try skin.apply(to:&result,rotation:orientation)
            return result
        }
        for i in result.indices {
            let p = parent*SIMD4(orientation.act(result[i]*scale)+translation,1)
            guard p.x.isFinite,p.y.isFinite,p.z.isFinite else { throw RigFile.malformed }
            result[i] = Point(p.x,p.y,p.z)
        }
        return result
    }

    func mesh(_ pose: Pose) throws -> Mesh {
        let points = try posed(pose).map { ($0-center)*zoom }
        if let surface { return try shaded(points,surface:surface) }
        var output = Mesh()
        for (i,c) in colors.enumerated() {
            if i.isMultiple(of:2048) { try Task.checkCancellation() }
            let j = i*3
            output.triangle(points[indices[j]],points[indices[j+1]],points[indices[j+2]],c)
        }
        guard !output.vertices.isEmpty else { throw StudioError("The rig has no visible surface.") }
        return output
    }

    /// Reconstruct area-weighted normals after all morphs and transforms.
    /// A collapsed triangle still occupies three slots so the renderer can
    /// keep its immutable UV and draw buffers across every expression.
    private func shaded(_ points: [Point], surface: RigSurface) throws -> Mesh {
        var groups = normalGroups
        for i in points.indices {
            let p = points[i]
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw RigFile.malformed }
            if groups[i] != i && points[groups[i]] != p { groups[i] = i }
        }
        var normals = [Point](repeating:.zero,count:points.count)
        for j in stride(from:0,to:indices.count,by:3) {
            if j.isMultiple(of:6144) { try Task.checkCancellation() }
            let a = indices[j], b = indices[j+1], c = indices[j+2]
            let normal = simd_cross(points[b]-points[a],points[c]-points[a])
            normals[groups[a]] += normal
            normals[groups[b]] += normal
            normals[groups[c]] += normal
        }
        for i in normals.indices where groups[i] == i {
            let length = simd_length(normals[i])
            guard length.isFinite else { throw RigFile.malformed }
            normals[i] = length > 0 ? normals[i]/length : Point(0,0,1)
        }
        var vertices = [Vertex]()
        vertices.reserveCapacity(indices.count)
        for i in indices {
            vertices.append(Vertex(position:points[i],normal:normals[groups[i]],color:vertexColors[i]))
        }
        return Mesh(vertices:vertices,surface:surface)
    }
}

extension Engine.Session {
    public func preview(rig: FaceRig,time: Double,fitLips: Bool) throws -> Preview {
        try preview(rig:rig,time:time,fit:S11Fit(lips:fitLips))
    }

    public func preview(rig: FaceRig,time: Double,fit: S11Fit = .source) throws -> Preview {
        let values = fit != .source || rig.supportsS11Contact
            ? try rigPose(rig.contactCalibration(),at:time,fit:fit) : pose(at:time)
        let mesh = try rig.mesh(Pose(values:values))
        return Preview(mesh:mesh,metrics:[],curves:curves,labels:["Jaw","Funnel","Blink"],duration:duration)
    }
}

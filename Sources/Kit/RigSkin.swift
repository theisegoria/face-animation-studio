import simd

/// A single animated head joint. Its descendants follow it in their authored
/// rest poses. Joints outside that subtree (including the torso) remain fixed.
struct RigSkin: Sendable {
    struct Influence: Sendable {
        let joints: SIMD4<UInt8>
        let weights: SIMD4<Float>
    }

    let head: Int
    let jointCount: Int
    private let parent: simd_float4x4
    private let offset, scale: Point
    private let fixed: [simd_float4x4]
    private let moving: [(slot: Int, relative: simd_float4x4)]
    private(set) var influences = [Influence]()

    /// The caller has already validated each reachable node's transform and
    /// the uniqueness of its path. The traversal is in parent-first order.
    init(input: RigFile, index: Int, mesh: Int, order: [Int], parents: [Int],
         local: [simd_float4x4], world: [simd_float4x4]) throws {
        let nodes = input.file.nodes
        guard let skins = input.file.skins, skins.indices.contains(index) else { throw RigFile.malformed }
        let skin = skins[index]
        let reached = Set(order)
        guard (1...256).contains(skin.joints.count), Set(skin.joints).count == skin.joints.count,
              skin.joints.allSatisfy({ reached.contains($0) && $0 != mesh }) else { throw RigFile.malformed }
        let heads = skin.joints.filter { nodes[$0].name?.lowercased() == "head" }
        guard heads.count == 1, let head = heads.first, nodes[head].matrix == nil else {
            throw StudioError("Use one joint named Head with separate translation, rotation and scale.")
        }

        // An explicit skeleton must contain every joint. Without one, all
        // joints must still belong to a single tree in the active scene.
        var root = skin.skeleton ?? skin.joints[0]
        guard reached.contains(root) else { throw RigFile.malformed }
        if skin.skeleton == nil {
            while parents[root] >= 0 { root = parents[root] }
        }
        var within = Set<Int>()
        var relative = [Int:simd_float4x4]()
        for id in order {
            if id == root || within.contains(parents[id]) { within.insert(id) }
            if id == head { relative[id] = matrix_identity_float4x4 }
            else if let previous = relative[parents[id]] { relative[id] = previous * local[id] }
        }
        guard skin.joints.allSatisfy(within.contains) else { throw RigFile.malformed }

        let binds = try input.inverseBinds(skin.inverseBindMatrices,joints:skin.joints.count)
        var fixed = [simd_float4x4](), moving = [(Int,simd_float4x4)]()
        for (slot,id) in skin.joints.enumerated() {
            fixed.append(world[id] * binds[slot])
            if let r = relative[id] { moving.append((slot,r * binds[slot])) }
        }
        self.head = head
        jointCount = skin.joints.count
        self.fixed = fixed
        self.moving = moving
        parent = parents[head] < 0 ? matrix_identity_float4x4 : world[parents[head]]
        let t = nodes[head].translation ?? [0,0,0], s = nodes[head].scale ?? [1,1,1]
        offset = Point(t[0],t[1],t[2])
        scale = Point(s[0],s[1],s[2])
    }

    mutating func append(_ primitive: RigFile.Primitive, vertices: Int, input: RigFile) throws {
        influences += try input.influences(primitive.attributes,count:vertices,joints:jointCount)
    }

    /// Apply the skin in world space after morphing in mesh space. Per glTF,
    /// the skinned mesh node's own transform does not enter this calculation.
    func apply(to points: inout [Point], rotation: simd_quatf) throws {
        guard points.count == influences.count else { throw RigFile.malformed }
        var transform = simd_float4x4(rotation)
        transform.columns.0 *= scale.x
        transform.columns.1 *= scale.y
        transform.columns.2 *= scale.z
        transform.columns.3 = SIMD4(offset,1)
        let headWorld = parent * transform
        var palette = fixed
        for (slot,delta) in moving { palette[slot] = headWorld * delta }
        for i in points.indices {
            if i.isMultiple(of:2048) { try Task.checkCancellation() }
            let p = SIMD4(points[i],1), v = influences[i]
            var q = SIMD4<Float>.zero
            for k in 0..<4 where v.weights[k] > 0 {
                q += (palette[Int(v.joints[k])] * p) * v.weights[k]
            }
            let xyz = Point(q.x,q.y,q.z)
            guard xyz.x.isFinite, xyz.y.isFinite, xyz.z.isFinite, abs(xyz).max() < 1e8 else {
                throw RigFile.malformed
            }
            points[i] = xyz
        }
    }
}

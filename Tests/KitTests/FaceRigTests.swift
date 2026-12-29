import FaceRuntime
import Foundation
import Testing
import simd
@testable import StudioKit

private typealias JSONObject = [String:Any]
private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples")

private func grid() throws -> Data { try Data(contentsOf:examples.appendingPathComponent("RigGrid.gltf")) }
private func metadata(_ data: Data) throws -> JSONObject {
    try #require(JSONSerialization.jsonObject(with:data) as? JSONObject)
}

private func altered(_ edit: (inout JSONObject) -> Void) throws -> Data {
    var root = try metadata(grid())
    edit(&root)
    return try JSONSerialization.data(withJSONObject:root,options:[.sortedKeys])
}

private func binaryRig() throws -> Data {
    let file = try RigFile(grid())
    var bin = file.buffers[0]
    var json = try altered { $0["buffers"] = [["byteLength":bin.count]] }
    while !bin.count.isMultiple(of:4) { bin.append(0) }
    while !json.count.isMultiple(of:4) { json.append(32) }
    var out = Data("glTF".utf8)
    func word(_ value: UInt32) { withUnsafeBytes(of:value.littleEndian) { out.append(contentsOf:$0) } }
    word(2); word(UInt32(json.count+bin.count+28))
    word(UInt32(json.count)); word(0x4e4f534a); out += json
    word(UInt32(bin.count)); word(0x004e4942); out += bin
    return out
}

func animatedChannels(_ data: Data,node: Int = 1) throws -> [[Float]] {
    let root = try metadata(data)
    let clips = try #require(root["animations"] as? [JSONObject])
    let last = try #require(clips.last)
    let paths = try #require(last["channels"] as? [JSONObject])
    let targets = paths.compactMap { $0["target"] as? JSONObject }
    #expect(targets.compactMap { $0["node"] as? Int } == [node,node])
    #expect(targets.compactMap { $0["path"] as? String } == ["weights","rotation"])
    let samplers = try #require(last["samplers"] as? [JSONObject])
    let buffers = try #require(root["buffers"] as? [JSONObject])
    let views = try #require(root["bufferViews"] as? [JSONObject])
    let accessors = try #require(root["accessors"] as? [JSONObject])
    // Decode independently of the rig reader or its accessor functions.
    return try [samplers[0]["input"],samplers[0]["output"],samplers[1]["output"]].map { value in
        let id = try #require(value as? Int)
        let index = try #require(accessors[id]["bufferView"] as? Int)
        let ref = try #require(views[index]["buffer"] as? Int)
        let uri = try #require(buffers[ref]["uri"] as? String)
        let bytes = try #require(Data(base64Encoded:String(uri.split(separator:",")[1])))
        let offset = try #require(views[index]["byteOffset"] as? Int)
        let length = try #require(views[index]["byteLength"] as? Int)
        let count = try #require(accessors[id]["count"] as? Int)
        #expect(length == count*(accessors[id]["type"] as? String == "VEC4" ? 16:4))
        guard offset+length <= bytes.count else { throw StudioError("Invalid animation range.") }
        return bytes.withUnsafeBytes { raw in
            stride(from:offset,to:offset+length,by:4).map {
                Float(bitPattern:UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:$0,as:UInt32.self)))
            }
        }
    }
}

private func maskVertices(_ file: RigFile, weights: [Float], frame: Int) throws -> [Point] {
    let primitive = try #require(file.file.meshes.first?.primitives.first)
    let targets = try #require(primitive.targets)
    let base = try #require(primitive.attributes["POSITION"])
    var points = try file.points(base)
    try #require(targets.count == 52)
    try #require(weights.count >= (frame + 1) * targets.count)
    for i in targets.indices {
        let weight = weights[frame * targets.count + i]
        guard weight > 0 else { continue }
        let id = try #require(targets[i]["POSITION"])
        let delta = try file.points(id,count:points.count)
        for v in points.indices { points[v] += delta[v] * weight }
    }
    return points
}

@Test func maskMorphPlaybackPreservesJawClosureAndLift() throws {
    var open = Pose()
    open.values[57] = 1
    open.values[60] = 1
    open[.jawOpen] = 1
    var half = open
    half[.mouthClose] = 0.5
    half.values[53] = 0.25
    var closed = open
    closed[.mouthClose] = 1
    var lifted = closed
    lifted.pair(.mouthLowerDownLeft,0.7)
    lifted.pair(.mouthUpperUpLeft,0.65)
    lifted[.mouthShrugUpper] = 0.5
    let poses = [open,half,closed,lifted]
    let source = Track(captured:poses.map { $0.values },durationMicroseconds:50_000,emotion:"neutral")
    let track = try Track(source.encoded())
    let json = try track.gltf()
    let channels = try animatedChannels(json,node:0)
    let file = try RigFile(json)
    try #require(channels[1].count == 52 * poses.count)
    #expect(channels[1].allSatisfy { (0...1).contains($0) })
    #expect(channels[1][3*52 + Shape.mouthShrugUpper.rawValue] == 1)
    for (frame,expression) in poses.enumerated() {
        let points = try maskVertices(file,weights:channels[1],frame:frame)
        let preview = Mask(expression).points
        try #require(preview.count == points.count)
        let error = zip(points,preview).reduce(Float.zero) { max($0,abs($1.0.y - $1.1.y)) }
        #expect(error < 1e-6)
        if frame < 3 {
            let distance = zip(points,preview).reduce(Float.zero) { max($0,simd_distance($1.0,$1.1)) }
            #expect(distance < 1e-6)
        }
    }
    let turn = Engine.orientation(half).vector
    #expect(Array(channels[2][4..<8]) == [turn.x,turn.y,turn.z,turn.w])
    #expect(try RigFile(track.gltf(binary:true)).buffers == file.buffers)
    #expect(track.frames == poses.map { $0.values })
    let rig = try FaceRig(data:grid())
    let original = try animatedChannels(rig.animated(track))[1]
    #expect(original == poses.flatMap { rig.weights($0.values) })
}

@Test func maskMorphPlaybackStopsVowelBleedAtSpeechContacts() throws {
    let speech = Speech(duration:1.58,visemes:[
        Segment(viseme:"aa",start:0,end:0.25,weight:1),
        Segment(viseme:"PP",start:0.25,end:0.5,weight:1),
        Segment(viseme:"aa",start:0.5,end:0.75,weight:1),
        Segment(viseme:"FF",start:0.75,end:1,weight:1)
    ],phonemeTrack:[])
    var project = Project()
    project.input = try JSONEncoder().encode(speech)
    let track = try Track(Performer(project))
    let keys = try animatedChannels(track.gltf(),node:0)[1]
    for frame in [15,45] {
        let pose = Pose(values:track.frames[frame])
        #expect(pose[.mouthClose] == 1)
        for shape in [Shape.mouthLowerDownLeft,.mouthLowerDownRight] {
            #expect(pose[shape] > 0)
            #expect(keys[frame*52 + shape.rawValue] == 0)
        }
        let contact: Shape = frame == 15 ? .mouthPressLeft : .mouthRollLower
        #expect(keys[frame*52 + contact.rawValue] == pose[contact])
    }
}

@Test func maskMorphPlaybackKeepsSquintingBlinksAndGazeInsideTheLids() throws {
    var rest = Pose()
    rest.values[57] = 1
    rest.values[60] = 1
    var pose = rest
    pose[.eyeBlinkLeft] = 1
    pose[.eyeSquintLeft] = 1
    pose[.eyeLookUpLeft] = 1
    pose[.eyeBlinkRight] = 0.45
    pose[.eyeSquintRight] = 0.2
    pose[.eyeWideRight] = 0.8
    pose[.eyeLookDownRight] = 0.7
    var up = rest
    up[.eyeWideLeft] = 1
    up[.eyeWideRight] = 0.5
    up.pair(.eyeLookUpLeft,1)
    var down = rest
    down[.eyeWideLeft] = 0.25
    down[.eyeWideRight] = 1
    down.pair(.eyeLookDownLeft,1)
    let poses = [rest,up,down,pose]
    let capture = Track(captured:poses.map { $0.values },durationMicroseconds:50_000,emotion:"neutral")
    let track = try Track(capture.encoded())
    let json = try track.gltf()
    let channels = try animatedChannels(json,node:0)
    try #require(channels[1].count == 52 * poses.count)
    #expect(channels[1].allSatisfy { (0...1).contains($0) })
    for shape in [Shape.eyeLookUpLeft,.eyeLookUpRight,.eyeLookDownLeft,.eyeLookDownRight] {
        let keys = stride(from:shape.rawValue,to:channels[1].count,by:52)
        #expect(keys.map { channels[1][$0] }.max() == 1)
    }

    // Reconstruct the glTF key from the actual position deltas. Adding raw
    // blink and squint made the left eye's vertical radius negative.
    let file = try RigFile(json)
    for (frame,expression) in poses.enumerated() {
        let points = try maskVertices(file,weights:channels[1],frame:frame)
        let preview = Mask(expression).points
        try #require(preview.count == points.count)
        let error = zip(points,preview).reduce(Float.zero) { max($0,abs($1.0.y - $1.1.y)) }
        #expect(error < 1e-6)
    }
    #expect(try RigFile(track.gltf(binary:true)).buffers == file.buffers)

    // Without extra travel the four named unit morphs keep their original range.
    up.pair(.eyeWideLeft,0)
    down.pair(.eyeWideLeft,0)
    let ordinary = Track(captured:[up.values,down.values],durationMicroseconds:16_000,emotion:"neutral")
    let ordinaryKeys = try animatedChannels(ordinary.gltf(),node:0)[1]
    #expect(ordinaryKeys == [up,down].flatMap { $0.values.prefix(52) })

    // The source track and a third-party rig keep their original channels.
    #expect(track.frames == poses.map { $0.values })
    let rig = try FaceRig(data:grid())
    let original = try animatedChannels(rig.animated(track))[1]
    #expect(original == poses.flatMap { rig.weights($0.values) })
}

@Test func morphExportPreservesBothPosesWhenFinalTimesRoundTogether() throws {
    var pose = Pose()
    pose.values[57] = 1
    pose.values[60] = 1
    var rows = Array(repeating:pose.values,count:1921)
    pose[.jawOpen] = 1
    pose.values[52] = 0.5
    rows.append(pose.values)
    let source = Track(captured:rows,durationMicroseconds:32_000_001,emotion:"neutral")
    let track = try Track(source.encoded())
    let n = track.frames.count
    let jaw = Shape.jawOpen.rawValue
    #expect(track.sampled(at:32)[jaw] == 0)
    #expect(track.sampled(at:32.000001)[jaw] == 1)
    #expect(Float(track.time(n-2)) == Float(track.time(n-1)))

    func check(_ json: Data, _ binary: Data, node: Int, width: Int, slot: Int) throws {
        let channels = try animatedChannels(json,node:node)
        let counts = channels.map(\.count)
        try #require(counts == [n,n*width,n*4])
        let times = channels[0], weights = channels[1], rotations = channels[2]
        #expect(times.indices.dropFirst().allSatisfy { times[$0-1] < times[$0] })
        #expect(Array(times.suffix(2)) == [32,Float(32).nextUp])
        #expect(weights[(n-2)*width+slot] == 0)
        #expect(weights[(n-1)*width+slot] == 1)
        #expect(Array(rotations.suffix(8).prefix(4)) == [0,0,0,1])
        let final = SIMD4<Float>(Array(rotations.suffix(4)))
        let expected = SIMD4<Float>(sin(Float(0.25)),0,0,cos(Float(0.25)))
        #expect(simd_distance(final,expected) < 1e-6)
        // The binary writer appends the same animation bytes to buffer zero.
        let text = try RigFile(json), glb = try RigFile(binary)
        let payload = try #require(text.buffers.last)
        #expect(glb.buffers[0].suffix(payload.count) == payload)
    }
    try check(track.gltf(),track.gltf(binary:true),node:0,width:52,slot:jaw)
    let rig = try FaceRig(data:grid())
    try check(rig.animated(track),rig.animated(track,binary:true),node:1,width:53,slot:51-jaw)
}

@Test func morphKeyTimesMoveOnlyACollidingEndpoint() {
    var still = Pose()
    still.values[57] = 1
    still.values[60] = 1
    for duration in [1,1_000_001,32_000_000,32_000_003,599_016_667,600_000_000] {
        let count = 1+(duration*60+999_999)/1_000_000
        let track = Track(captured:Array(repeating:still.values,count:count),
                          durationMicroseconds:duration,emotion:"neutral")
        let times = track.morphKeyTimes()
        #expect(times.count == count)
        #expect(times.indices.dropLast().allSatisfy { times[$0] == Float(Double($0)/60) })
        let end = Float(Double(duration)/1_000_000)
        #expect(times.last == (duration == 599_016_667 ? end.nextUp : end))
    }
}

@Test func importedRigSparsePositionsAndTransforms() throws {
    let original = try grid()
    let rig = try FaceRig(data:original)
    #expect(rig.summary.node == 1 && rig.summary.vertices == 208 && rig.summary.triangles == 104)
    #expect(rig.summary.slots == Array((0..<52).reversed()))
    let rest = try rig.posed(Pose())
    #expect(abs(rest[0].z-0.0025) < 1e-7)
    for channel in Shape.allCases {
        var p = Pose()
        p[channel] = 1
        let moving = try rig.posed(p)
        let changed = moving.indices.filter { moving[$0] != rest[$0] }
        let first = channel.rawValue*4+2
        #expect(changed == [first,first+1])
        #expect(simd_distance(moving[first]-rest[first],Point(0,0.19,0.04)) < 1e-6)
    }
    let altered = try altered { root in
        root["nodes"] = [["translation":[1,2,3],"children":[1]],
                         ["mesh":0,"rotation":[0,0,0,1],"scale":[2,3,4],"translation":[-1,0,1]]]
    }
    let transformed = try FaceRig(data:altered)
    let q = try transformed.posed(Pose())
    #expect(simd_distance(q[0],rest[0]*Point(2,3,4)+Point(0,2,4)) < 1e-5)
    let session = try Engine.Session(Project())
    let before = try session.project.encoded()
    let a = try session.preview(rig:rig,time:0)
    let b = try session.preview(rig:rig,time:0.5)
    #expect(a.mesh.vertices.count == 312 && a.mesh.vertices.map(\.position) != b.mesh.vertices.map(\.position))
    #expect(try session.project.encoded() == before)
}

@Test func importedRigMultiplePrimitivesAndRestOrientation() throws {
    let fixture = try altered { root in
        var meshes = root["meshes"] as! [JSONObject]
        let primitives = meshes[0]["primitives"] as! [JSONObject]
        meshes[0]["primitives"] = primitives + primitives
        root["meshes"] = meshes
        var nodes = root["nodes"] as! [JSONObject]
        nodes[1]["rotation"] = [0.0,0.0,sqrt(0.5),sqrt(0.5)]
        nodes[1]["weights"] = Array(repeating:Float.zero,count:52)+[0.75]
        root["nodes"] = nodes
    }
    let rig = try FaceRig(data:fixture)
    #expect(rig.summary.primitives == 2 && rig.summary.vertices == 416)
    let points = try rig.posed(Pose())
    let single = try FaceRig(data:grid()).posed(Pose())
    #expect(simd_distance(points[0],Point(-single[0].y,single[0].x,0.0075)) < 1e-6)
    #expect(points[208] == points[0])
    let track = try Track(Performer(Project()))
    let animation = try animatedChannels(rig.animated(track))
    for i in track.frames.indices {
        #expect(animation[1][53*i+52] == 0.75)
        let q = simd_quatf(vector:SIMD4<Float>(Array(animation[2][4*i..<(4*i+4)])))
        let p = Engine.orientation(Pose(values:track.frames[i])).act([1,0,0])
        #expect(simd_distance(q.act([1,0,0]),Point(-p.y,p.x,p.z)) < 1e-5)
    }
}

@Test func importedRigRoundsMovingGazeOnce() throws {
    let rig = try FaceRig(data:grid())
    var pose = Pose()
    pose.values[52] = -0.01504771038889885
    pose.values[53] = 0.2305886447429657
    let x = Double(pose.values[52])/2, y = Double(pose.values[53])/2
    // The roll angle is zero, so the half-angle expansion is exact in form.
    let reference = SIMD4<Float>(Float(sin(x)*cos(y)),Float(cos(x)*sin(y)),
                                 Float(-sin(y)*sin(x)),Float(cos(x)*cos(y)))
    #expect(rig.clipRotation(pose).vector == reference)
}

@Test func importedRigAnimationAndCParity() throws {
    var project = Project()
    project.input = try Data(contentsOf:examples.appendingPathComponent("Closures.speech-info.json"))
    project["emotion"] = 1
    let track = try Track(Performer(project))
    let rig = try FaceRig(data:grid())
    let output = try rig.animated(track)
    #expect(try rig.animated(track) == output)
    let exported = try animatedChannels(output)
    let n = track.frames.count
    #expect(exported.map(\.count) == [n,n*53,n*4])
    let src = try RigFile(grid()), dst = try RigFile(output)
    #expect(src.buffers[0] == dst.buffers[0])
    #expect(try FaceRig(data:output).summary.slots == rig.summary.slots)
    let borrowed = rig.summary.targetNames.map { strdup($0) }
    defer { for p in borrowed { free(p) } }
    let names = borrowed.map { $0.map { UnsafePointer<CChar>($0) } }
    for i in 0..<52 {
        let key = try #require(face_shape_name(UInt32(i)))
        #expect(String(cString:key) == FaceStyle.channels[i])
    }
    var map = face_morph_map()
    #expect(face_bind_morphs(&map,names,names.count) == 1)
    let bytes = try track.encoded()
    try bytes.withUnsafeBytes { raw in
        var line = face_track()
        guard face_open(&line,raw.baseAddress,raw.count) == 1 else { throw StudioError("Runtime rejected track.") }
        var worst: Float = 0
        for i in 0..<n {
            let seconds = track.time(i)
            #expect(exported[0][i] == Float(seconds))
            var pose = [Float](repeating:0,count:61)
            var weights = [Float](repeating:0,count:53)
            weights[52] = 0.25
            guard face_eval(&line,seconds,&pose) == 1,face_apply_morphs(&map,pose,&weights,53) == 1 else {
                throw StudioError("Runtime rejected channel binding.")
            }
            for j in 0..<53 { worst = max(worst,abs(weights[j]-exported[1][53*i+j])) }
            let q = Engine.orientation(Pose(values:track.frames[i])).vector
            let rotation = SIMD4<Float>(Array(exported[2][4*i..<(4*i+4)]))
            #expect(abs(abs(simd_dot(q,rotation))-1)<1e-5)
            #expect(exported[1][53*i+52] == 0.25)
        }
        print("Grid rig \(n) samples, \(n*53) weights. Peak C/Swift error \(worst).")
        #expect(worst <= 1e-6)
    }
    let second = try rig.animated(track)
    let replay = try FaceRig(data:second).animated(track)
    let object = try metadata(replay)
    #expect((object["animations"] as? [JSONObject])?.count == 2)
    #expect(try animatedChannels(replay) == exported)
}

@Test func glbRoundTripAndNoOverwrites() throws {
    let binary = try binaryRig()
    let rig = try FaceRig(data:binary)
    let line = try Track(Performer(Project()))
    let result = try rig.animated(line)
    #expect(try RigFile(result).buffers[0] == RigFile(binary).buffers[0])
    #expect(try animatedChannels(result) == animatedChannels(FaceRig(data:grid()).animated(line)))
    #expect(throws:StudioError.self) { try FaceRig(data:binary.dropLast()) }
    var malformed = binary
    malformed[12] = 255
    #expect(throws:StudioError.self) { try FaceRig(data:malformed) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    let input = folder.appendingPathComponent("Grid.gltf")
    try grid().write(to:input)
    #expect(throws:(any Error).self) { try rig.export(line,to:input) }
    #expect(try Data(contentsOf:input) == grid())
    let detail = try Engine.run(["rig-info",input.path])
    #expect(detail.contains("gridOffset"))
}

@Test func rigRejectsUntrustedInputs() throws {
    let invalid: [(inout JSONObject)->Void] = [
        { $0["images"] = [["uri":"local.png"]] },
        { $0["buffers"] = [["byteLength":100,"uri":"outside.bin"]] },
        { $0["nodes"] = [["children":[0],"mesh":0]] },
        { $0["nodes"] = [["skin":0,"mesh":0]] },
        { $0["nodes"] = [["mesh":0,"children":[1]],["mesh":0]] },
        { root in
            var views = root["bufferViews"] as! [JSONObject]
            // The first two bytes of a little-endian zero are duplicate sparse indices.
            views[3]["byteOffset"] = views[2]["byteOffset"]
            root["bufferViews"] = views
        },
        { root in
            var accessors = root["accessors"] as! [JSONObject]
            accessors[2].removeValue(forKey:"bufferView")
            root["accessors"] = accessors
        },
        { root in
            var views = root["bufferViews"] as! [JSONObject]
            views[0]["byteOffset"] = Int.max
            root["bufferViews"] = views
        },
        { root in
            var accessors = root["accessors"] as! [JSONObject]
            accessors[3]["count"] = Int.max
            root["accessors"] = accessors
        },
        { root in
            var meshes = root["meshes"] as! [JSONObject]
            meshes[0]["extras"] = ["targetNames":FaceStyle.channels+["jawOpen"]]
            root["meshes"] = meshes
        },
        { root in
            var meshes = root["meshes"] as! [JSONObject]
            meshes[0]["extras"] = ["targetNames":Array(FaceStyle.channels.dropFirst())]
            root["meshes"] = meshes
        }
    ]
    for edit in invalid {
        let input = try altered(edit)
        #expect(throws:StudioError.self) { try FaceRig(data:input) }
    }
}

#if canImport(Metal)
import Metal

/// This exercises the shipped shader without creating a window or accessing a
/// display. Use a single-sample target so it also works on non-MSAA devices.
func makeRigRenderer() throws -> (StudioKit.Mesh,Float,Float) throws -> [UInt32] {
    let gpu = try #require(MTLCreateSystemDefaultDevice())
    let shader = examples.deletingLastPathComponent().appendingPathComponent("App/Scene.metal")
    let library = try gpu.makeLibrary(source:String(contentsOf:shader,encoding:.utf8),options:nil)
    let pipeline = MTLRenderPipelineDescriptor()
    pipeline.vertexFunction = library.makeFunction(name:"sceneVertex")
    pipeline.fragmentFunction = library.makeFunction(name:"sceneFragment")
    pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
    pipeline.depthAttachmentPixelFormat = .depth32Float
    let compiled = try gpu.makeRenderPipelineState(descriptor:pipeline)
    let depth = MTLDepthStencilDescriptor()
    depth.depthCompareFunction = .less
    depth.isDepthWriteEnabled = true
    let depthState = try #require(gpu.makeDepthStencilState(descriptor:depth))
    let queue = try #require(gpu.makeCommandQueue())
    let size = 512
    func target(_ format: MTLPixelFormat,_ storage: MTLStorageMode) throws -> MTLTexture {
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:size,height:size,mipmapped:false)
        spec.storageMode = storage
        spec.usage = .renderTarget
        return try #require(gpu.makeTexture(descriptor:spec))
    }
    let color = try target(.bgra8Unorm_srgb,.shared)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
    pass.colorAttachments[0].storeAction = .store
    pass.depthAttachment.texture = try target(.depth32Float,.private)
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.clearDepth = 1
    pass.depthAttachment.storeAction = .dontCare
    return { mesh,yaw,zoom in
        let buffer = try #require(mesh.vertices.withUnsafeBytes { raw in
            gpu.makeBuffer(bytes:raw.baseAddress!,length:raw.count,options:.storageModeShared)
        })
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor:pass))
        var camera = SIMD4<Float>(yaw,0,zoom,1)
        encoder.setRenderPipelineState(compiled)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(buffer,offset:0,index:0)
        encoder.setVertexBytes(&camera,length:MemoryLayout<SIMD4<Float>>.stride,index:1)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:mesh.vertices.count)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        var pixels = [UInt32](repeating:0,count:size*size)
        pixels.withUnsafeMutableBytes { bytes in
            color.getBytes(bytes.baseAddress!,bytesPerRow:4*size,from:MTLRegionMake2D(0,0,size,size),mipmapLevel:0)
        }
        return pixels
    }
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func importedRigOffscreenFrames() throws {
    let draw = try makeRigRenderer()
    let rig = try FaceRig(data:grid())
    var p = Project()
    p.input = try Data(contentsOf:examples.appendingPathComponent("Closures.speech-info.json"))
    p["head"] = 0
    let session = try Engine.Session(p)
    var images = [[UInt32]]()
    for time in [0.06,0.24,0.46,0.80] {
        let mesh = try session.preview(rig:rig,time:time/session.duration).mesh
        let pixels = try draw(mesh,0,1)
        let coverage = pixels.filter { $0 & 0xffffff != 0 }.count
        print("RigGrid Metal \(time) s · \(coverage) coloured pixels")
        #expect(coverage > 1000 && !images.contains(pixels))
        images.append(pixels)
    }
}

#endif

/// Small bent surface with a UV split, a collapsed triangle and a second material.
/// Distinct marker bytes let these CPU tests check binding without decoding images.
private func surfaceFixture(_ modify: (inout JSONObject) -> Void = { _ in }) throws -> Data {
    var blob = Data()
    var views = [JSONObject]()
    func view<T>(_ values: [T], stride: Int? = nil) -> Int {
        while !blob.count.isMultiple(of:4) { blob.append(0) }
        let bytes = values.withUnsafeBytes { Data($0) }
        var v: JSONObject = ["buffer":0, "byteOffset":blob.count, "byteLength":bytes.count]
        if let stride { v["byteStride"] = stride }
        views.append(v)
        blob.append(bytes)
        return views.count-1
    }
    let positions: [Float] = [0,0,0, 1,0,0, 0,1,0, 1,1,1, 1,0,0, 0,1,0]
    let normals: [Float] = Array(repeating:[Float(0),0,1],count:6).flatMap { $0 }
    let uvs: [UInt16] = [0,0,99,99, 65535,0,99,99, 0,65535,99,99,
                         65535,65535,99,99, 32768,0,99,99, 0,32768,99,99]
    let elements: [UInt8] = [0,1,2, 1,1,1, 4,3,5]
    let deltas: [Float] = [0,0,0, 0,0,0, 0,0,0, 0,0,-1, 0,0,0, 0,0,0]
    let accessors: [JSONObject] = [
        ["bufferView":view(positions),"componentType":5126,"type":"VEC3","count":6],
        ["bufferView":view(normals),"componentType":5126,"type":"VEC3","count":6],
        ["bufferView":view(uvs,stride:8),"componentType":5123,"normalized":true,"type":"VEC2","count":6],
        ["bufferView":view(elements),"componentType":5121,"type":"SCALAR","count":9],
        ["bufferView":view(deltas),"componentType":5126,"type":"VEC3","count":6],
        ["componentType":5126,"type":"VEC3","count":6]
    ]
    let image = view([11,22,33,44] as [UInt8])
    let material: JSONObject = [
        "name":"Skin", "normalTexture":["index":1],
        "pbrMetallicRoughness":["baseColorFactor":[0.25,0.5,0.75,1.0],
                               "baseColorTexture":["index":0],"metallicRoughnessTexture":["index":2]] as JSONObject
    ]
    let clear: JSONObject = ["name":"Cornea","alphaMode":"BLEND",
                             "pbrMetallicRoughness":["baseColorFactor":[0.0,0.0,0.0,0.05]]]
    let targets = FaceStyle.channels.map { ["POSITION":$0 == "jawOpen" ? 4 : 5] }
    let face: JSONObject = ["attributes":["POSITION":0,"NORMAL":1,"TEXCOORD_0":2],
                            "indices":3,"material":0,"targets":targets]
    let eye: JSONObject = ["attributes":["POSITION":0],"indices":3,"material":1,"targets":targets]
    let mesh: JSONObject = ["primitives":[face,eye],"extras":["targetNames":FaceStyle.channels]]
    let images: [JSONObject] = [["uri":"data:image/png;base64,AQIDBA=="],
                                ["uri":"data:image/jpeg;base64,BQYHCA=="],
                                ["bufferView":image,"mimeType":"image/png"]]
    var root: JSONObject = [
        "asset":["version":"2.0"],"scenes":[["nodes":[0]]],"nodes":[["mesh":0]],"meshes":[mesh],
        "buffers":[["byteLength":blob.count,"uri":"data:application/octet-stream;base64,"+blob.base64EncodedString()] as JSONObject],
        "bufferViews":views,"accessors":accessors,"materials":[material,clear],
        "textures":[["source":2],["source":1],["source":0]],"images":images
    ]
    modify(&root)
    return try JSONSerialization.data(withJSONObject:root,options:[.sortedKeys])
}

@Test func rigSurfaceBindingsFollowExpandedTrianglesAndRetainDegenerates() throws {
    #expect(MemoryLayout<Vertex>.stride == 48)
    let rig = try FaceRig(data:surfaceFixture())
    let mesh = try rig.mesh(Pose())
    let surface = try #require(mesh.surface)
    #expect(mesh.vertices.count == 18 && surface.uv.count == 18)
    #expect(surface.parts.map(\.range) == [0..<9,9..<18])
    let skin = surface.parts[0], eye = surface.parts[1]
    #expect(skin.name == "Skin" && !skin.blended && skin.factor == [0.25,0.5,0.75,1])
    #expect(skin.baseColor == Data([11,22,33,44]) && skin.normal == Data([5,6,7,8]))
    #expect(skin.roughness == Data([1,2,3,4]))
    #expect(eye.name == "Cornea" && eye.blended && eye.factor.w == 0.05 && eye.baseColor == nil)
    #expect(surface.uv[0] == [0,0] && surface.uv[1] == [1,0] && surface.uv[2] == [0,1])
    #expect(surface.uv[3...5].allSatisfy { $0 == [1,0] })
    #expect(surface.uv[6] == [Float(32768)/65535,0] && surface.uv[7] == [1,1])
    #expect(surface.uv[9...].allSatisfy { $0 == .zero })
    #expect(mesh.vertices[0].color == [1,1,1])
    let seam = mesh.vertices[1].normal
    #expect(simd_distance(seam,simd_normalize(Point(-1,-1,2))) < 1e-6)
    #expect(mesh.vertices[6].normal == seam && mesh.vertices[10].normal == [0,0,1])
    var pose = Pose()
    let jaw = try #require(FaceStyle.channels.firstIndex(of:"jawOpen"))
    pose.values[jaw] = 1
    let moved = try rig.mesh(pose)
    #expect(moved.surface === surface && moved.vertices.count == mesh.vertices.count)
    #expect(moved.vertices[1].normal == [0,0,1])
    #expect(moved.vertices[7].position != mesh.vertices[7].position)
    #expect(try FaceRig(data:grid()).mesh(Pose()).surface == nil)
}

@Test func rigSurfaceRejectsInvalidUVAndTextureReferences() throws {
    let invalid: [(inout JSONObject)->Void] = [
        { $0["textures"] = [["source":Int.max]] },
        { $0["textures"] = [["source":9],["source":1],["source":0]] },
        { $0["images"] = [["uri":"file:///private/unavailable.png"]] },
        { $0["images"] = [["uri":"data:image/png;base64,!!"],["uri":"data:image/jpeg;base64,AQID"],["uri":"data:image/png;base64,AA=="]] },
        { root in
            var material = root["materials"] as! [JSONObject]
            material[0]["normalTexture"] = ["index":-1]
            root["materials"] = material
        }
    ]
    for edit in invalid {
        let data = try surfaceFixture(edit)
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
    let failures: [JSONObject] = [["count":Int.max],["type":"VEC4"],["byteOffset":Int.max],
                                   ["normalized":false],["bufferView":Int.max],["componentType":5125]]
    for failure in failures {
        let data = try surfaceFixture { root in
            var accessors = root["accessors"] as! [JSONObject]
            for (key,value) in failure { accessors[2][key] = value }
            root["accessors"] = accessors
        }
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
}

@Test func rigSurfaceFloatUVsAndAnimatedRoundTrip() throws {
    func fixture(_ value: Float) throws -> Data {
        try surfaceFixture { root in
            let packed: [Float] = [value,0.5, 1,0, 0,1, 1,1, 0,1, 1,1]
            var buffers = root["buffers"] as! [JSONObject]
            let prefix = "data:application/octet-stream;base64,"
            let bytes = packed.withUnsafeBytes { Data($0) }
            buffers.append(["byteLength":bytes.count,"uri":prefix+bytes.base64EncodedString()])
            var views = root["bufferViews"] as! [JSONObject]
            views[2] = ["buffer":1,"byteLength":bytes.count]
            var accessors = root["accessors"] as! [JSONObject]
            accessors[2] = ["bufferView":2,"componentType":5126,"type":"VEC2","count":6]
            root["buffers"] = buffers
            root["bufferViews"] = views
            root["accessors"] = accessors
        }
    }
    let rig = try FaceRig(data:fixture(-0.25))
    let first = try #require(try rig.mesh(Pose()).surface)
    #expect(first.uv[0] == [-0.25,0.5])
    let animated = try rig.animated(Track(Performer(Project())))
    let second = try #require(try FaceRig(data:animated).mesh(Pose()).surface)
    #expect(first.uv == second.uv)
    #expect(first.parts[0].baseColor == second.parts[0].baseColor)
    for value: Float in [.nan,.infinity,-.infinity] {
        let data = try fixture(value)
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
}

@Test func rigSurfaceUnsupportedMappingFallsBackToLegacyGeometry() throws {
    let data = try surfaceFixture { root in
        var materials = root["materials"] as! [JSONObject]
        var pbr = materials[0]["pbrMetallicRoughness"] as! JSONObject
        pbr["baseColorTexture"] = ["index":0,"texCoord":1]
        pbr["metallicRoughnessTexture"] = ["index":2,
            "extensions":["KHR_texture_transform":["offset":[1,0]]]] as JSONObject
        materials[0]["pbrMetallicRoughness"] = pbr
        materials[0]["normalTexture"] = nil
        root["materials"] = materials
    }
    let mesh = try FaceRig(data:data).mesh(Pose())
    #expect(mesh.surface == nil)
    #expect(mesh.vertices.count == 12)
    #expect(mesh.vertices[0].color == [0.25,0.5,0.75])
}

@Test func rigSurfaceS11() throws {
    let rig = try FaceRig(contentsOf:examples.appendingPathComponent("S11.glb"))
    let mesh = try rig.mesh(Pose())
    let surface = try #require(mesh.surface)
    #expect(mesh.vertices.count == 187494)
    #expect(surface.uv.count == mesh.vertices.count)
    #expect(surface.parts.map(\.name) == ["Head_Skin","Eye_L","Eye_R","Teeth","Cornea_L","Cornea_R"])
    #expect(surface.parts.filter(\.blended).count == 2)
    #expect(surface.parts[0].roughness != nil)
    #expect(surface.parts.prefix(4).allSatisfy { $0.baseColor != nil && $0.normal != nil })
    #expect(mesh.vertices.allSatisfy { abs(simd_length($0.normal)-1) < 0.0001 })
}

/// One non-joint parent, a translated mesh (ignored for skinning), a head
/// with a static descendant, and one pinned influence. No inverse bind
/// accessor means identity. The joint array deliberately differs from node order.
private func jointGrid(_ change: (inout JSONObject) -> Void = { _ in }) throws -> Data {
    try altered { root in
        var buffers = root["buffers"] as! [JSONObject]
        var views = root["bufferViews"] as! [JSONObject]
        var accessors = root["accessors"] as! [JSONObject]
        var meshes = root["meshes"] as! [JSONObject]
        var primitives = meshes[0]["primitives"] as! [JSONObject]
        var attributes = primitives[0]["attributes"] as! [String:Int]
        var bytes = Data()
        let bufferID = buffers.count
        func add(_ key: String, _ component: Int, _ block: Data) {
            attributes[key] = accessors.count
            accessors.append(["componentType":component,"count":208,"type":"VEC4","bufferView":views.count])
            views.append(["buffer":bufferID,"byteOffset":bytes.count,"byteLength":block.count])
            bytes += block
        }
        let indices = Array(repeating:[0,1,2,0] as [UInt16],count:208).flatMap { $0 }
        let weights = Array(repeating:[0.25,0.25,0.5,0] as [Float],count:208).flatMap { $0 }
        add("JOINTS_0",5123,indices.withUnsafeBytes { Data($0) })
        add("WEIGHTS_0",5126,weights.withUnsafeBytes { Data($0) })
        buffers.append(["byteLength":bytes.count,"uri":"data:application/octet-stream;base64,"+bytes.base64EncodedString()])
        primitives[0]["attributes"] = attributes
        meshes[0]["primitives"] = primitives
        root["meshes"] = meshes
        root["buffers"] = buffers
        root["bufferViews"] = views
        root["accessors"] = accessors
        root["nodes"] = [
            ["translation":[0,2,0],"children":[1,2]],
            ["mesh":0,"skin":0,"translation":[-101,0,0]],
            ["translation":[1,0,0],"children":[3]],
            ["name":"head","children":[4],"translation":[0.5,0,0]],
            ["name":"Eyes","translation":[0,0,2]]
        ] as [JSONObject]
        root["skins"] = [["joints":[4,2,3],"skeleton":2] as JSONObject]
        change(&root)
    }
}

@Test func skinUsesJointSlotsAndHeadSubtreeAfterMorphs() throws {
    let bytes = try jointGrid()
    let source = try RigFile(bytes)
    let values = try source.influences(source.file.meshes[0].primitives[0].attributes,count:208,joints:3)
    #expect(values.count == 208 && values.first?.weights == [0.25,0.25,0.50,0])
    let rig = try FaceRig(data:bytes)
    #expect(rig.summary.headJoint == 3)
    let plain = try FaceRig(data:grid())
    var pose = Pose()
    pose[.jawOpen] = 0.85
    let original = try plain.posed(pose)
    pose.values[53] = 0.57
    let moved = try rig.posed(pose)
    let turn = simd_quatf(angle:0.57,axis:[0,1,0])
    let offset = Point(1.5,2,0)
    var peak: Float = 0
    for (p,v) in zip(original,moved) {
        let eye = offset + turn.act(p+Point(0,0,2))
        let torso = p + Point(1,2,0)
        let head = offset + turn.act(p)
        let expected = 0.25*(eye+torso) + 0.5*head
        peak = max(peak,simd_distance(expected,v))
    }
    #expect(peak < 0.000001)
    let output = try rig.animated(Track(Performer(Project())))
    let reopened = try FaceRig(data:output)
    #expect(try reopened.posed(pose) == moved)
    let root = try metadata(output)
    let animation = try #require((root["animations"] as? [JSONObject])?.last)
    let channels = try #require(animation["channels"] as? [JSONObject])
    let targets = channels.compactMap { $0["target"] as? JSONObject }
    #expect(targets.compactMap { $0["node"] as? Int } == [1,3])
    #expect(targets.compactMap { $0["path"] as? String } == ["weights","rotation"])
}

@Test func skinRejectsAmbiguousAndMalformedBindings() throws {
    for skin in [
        ["joints":[2,2,3]], ["joints":[2,4]], ["joints":[2,3,34]], ["joints":[3,1,2]],
        ["joints":[2,3,4],"skeleton":3], ["joints":[4,2,3],"inverseBindMatrices":0]
    ] as [JSONObject] {
        let data = try jointGrid { $0["skins"] = [skin] }
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
    for kind in 0..<11 {
        let data = try jointGrid { root in
            var buffers = root["buffers"] as! [JSONObject]
            let id = buffers.count-1
            let uri = buffers[id]["uri"] as! String
            var bytes = Data(base64Encoded:String(uri.split(separator:",")[1]))!
            var accessors = root["accessors"] as! [JSONObject]
            let weights = accessors.count-1
            var nodes = root["nodes"] as! [JSONObject]
            var meshes = root["meshes"] as! [JSONObject]
            var primitives = meshes[0]["primitives"] as! [JSONObject]
            var attrs = primitives[0]["attributes"] as! [String:Int]
            switch kind {
            case 0: bytes[0] = 3 // Beyond the joint array.
            case 1: bytes[0] = 1 // Repeated nonzero influence.
            case 2: bytes[208*8+3] = 0 // Sum differs from one.
            case 3: bytes[208*8+3] = 0xff // Negative weight.
            case 4: bytes[208*8+2] = 0xff; bytes[208*8+3] = 0x7f // NaN.
            case 5: nodes[4]["name"] = "Head"
            case 6: attrs["WEIGHTS_1"] = weights
            case 7: attrs["JOINTS_0"] = nil
            case 8: accessors[weights]["count"] = Int.max
            case 9: accessors[weights-1]["normalized"] = true
            default: accessors[weights]["normalized"] = true
            }
            buffers[id]["uri"] = "data:application/octet-stream;base64,"+bytes.base64EncodedString()
            root["buffers"] = buffers
            root["accessors"] = accessors
            root["nodes"] = nodes
            primitives[0]["attributes"] = attrs
            meshes[0]["primitives"] = primitives
            root["meshes"] = meshes
        }
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
}

@Test func skinS11PinsShouldersAndCarriesFacialPartsThroughTurns() throws {
    let rig = try FaceRig(contentsOf:examples.appendingPathComponent("S11.glb"))
    #expect(rig.summary.headJoint == 2 && rig.summary.node == 0)
    let neutral = try rig.posed(Pose())
    var expression = Pose()
    expression[.jawOpen] = 0.7
    expression[.eyeBlinkRight] = 0.6
    let local = try rig.posed(expression)
    expression.values[52] = -0.1
    expression.values[53] = 0.6
    expression.values[54] = 0.08
    let turn = try rig.posed(expression)
    let rotation = rig.clipRotation(expression)
    let pivot = Point(0,-0.026,-0.006)
    var pinned = 0, full = 0, blended = 0
    var peak: Float = 0
    for i in local.indices {
        let expected = pivot + rotation.act(local[i]-pivot)
        if neutral[i].y <= -0.139 {
            pinned += 1
            peak = max(peak,simd_distance(turn[i],local[i]))
        } else if i >= 24408 || neutral[i].y >= -0.045 || neutral[i].z > 0.095 {
            full += 1
            peak = max(peak,simd_distance(turn[i],expected))
        } else if simd_distance(turn[i],local[i]) > 0.00001 && simd_distance(turn[i],expected) > 0.00001 {
            blended += 1
            let segment = expected-local[i]
            let t = simd_dot(turn[i]-local[i],segment)/simd_length_squared(segment)
            let onSegment = local[i] + min(1,max(0,t))*segment
            peak = max(peak,simd_distance(turn[i],onSegment))
        }
    }
    print("S-11 motion check",pinned,"shoulder anchors",full,"head samples",blended,"intermediate",peak,"metres max")
    #expect(pinned > 800 && full > 26000 && blended > 1500)
    #expect(peak < 0.000001)
}

@Test func binaryAnimationKeepsRigBuffersAndClipOrder() throws {
    let line = try Track(Performer(Project()))
    let odd = try altered { root in
        var buffers = root["buffers"] as! [JSONObject]
        let uri = buffers[0]["uri"] as! String
        var data = Data(base64Encoded:String(uri.split(separator:",")[1]))!
        while data.count.isMultiple(of:4) { data.append(77) }
        buffers[0]["uri"] = "data:application/octet-stream;base64,"+data.base64EncodedString()
        buffers[0]["byteLength"] = data.count
        root["buffers"] = buffers
    }
    for file in try [grid(),odd,binaryRig(),jointGrid()] {
        let rig = try FaceRig(data:file)
        let source = try RigFile(file)
        let json = try RigFile(rig.animated(line))
        let result = try rig.animated(line,binary:true)
        #expect(try result == rig.animated(line,binary:true))
        let glb = try RigFile(result)
        #expect(result.starts(with:"glTF".utf8) && result.count.isMultiple(of:4))
        #expect(glb.buffers.count == source.buffers.count)
        #expect(glb.buffers[0].prefix(source.buffers[0].count) == source.buffers[0])
        #expect(glb.buffers.dropFirst() == source.buffers.dropFirst())
        let offset = (source.buffers[0].count+3)/4*4
        #expect(glb.buffers[0][source.buffers[0].count..<offset].allSatisfy { $0 == 0 })
        #expect(glb.buffers[0].dropFirst(offset) == json.buffers.last)
        #expect(glb.file.bufferViews.suffix(3).allSatisfy { $0.buffer == 0 && ($0.byteOffset ?? -1)%4 == 0 })
        let reopened = try FaceRig(data:result)
        let pose = Pose(values:line.frames[line.frames.count/2])
        #expect(try reopened.posed(pose) == rig.posed(pose))
        let again = try RigFile(reopened.animated(line,binary:true))
        #expect(again.buffers[0].prefix(glb.buffers[0].count) == glb.buffers[0])
        let clips = try #require(try metadata(again.json)["animations"] as? [JSONObject])
        #expect(clips.count == 2)
    }
}

@Test func binaryMaskAndBundledSkinUseOneEmbeddedBuffer() throws {
    let line = try Track(Performer(Project()))
    let mask = try RigFile(line.gltf(binary:true))
    #expect(mask.file.buffers.count == 1 && mask.file.buffers[0].uri == nil)
    #expect(try mask.buffers == RigFile(line.gltf()).buffers)
    let rig = try FaceRig(contentsOf:examples.appendingPathComponent("S11.glb"))
    let output = try rig.animated(line,binary:true)
    let model = try RigFile(output)
    #expect(output.count < 43*1024*1024 && model.file.buffers.count == 1)
    #expect(model.file.skins?.first?.joints == [1,2])
    let readback = try FaceRig(data:output)
    let pose = Pose(values:line.frames[20])
    #expect(try readback.posed(pose) == rig.posed(pose))
    #expect(readback.summary.headJoint == 2)
}

@Test func binaryRigCLIAndEditorAgreeWithoutOverwritingInput() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:dir) }
    let source = dir.appendingPathComponent("Original.glb")
    let file = try binaryRig()
    try file.write(to:source)
    let line = examples.appendingPathComponent("Prosody.speech-info.json")
    let track = dir.appendingPathComponent("Motion.facetrack")
    let output = dir.appendingPathComponent("Take.glb")
    let viaTrack = dir.appendingPathComponent("ViaTrack.glb")
    let bake = ["bake",line.path,"--rig",source.path,"--out"]
    _ = try Engine.run(bake+[output.path])
    _ = try Engine.run(["bake",line.path,"--out",track.path])
    _ = try Engine.run(["convert",track.path,"--rig",source.path,"--out",viaTrack.path])
    let model = try Data(contentsOf:output)
    #expect(try model == Data(contentsOf:viaTrack))
    let rig = try FaceRig(data:file)
    let editor = dir.appendingPathComponent("Editor.glb")
    var project = Project()
    project.input = try Data(contentsOf:line)
    let command = try Track(Data(contentsOf:track))
    project["seed"] = Double(command.seed)
    project["emotion"] = Double(try #require(Engine.emotions.firstIndex(of:command.emotion)))
    try rig.export(project,to:editor)
    #expect(try Data(contentsOf:editor) == model)
    #expect(throws:(any Error).self) { try Engine.run(bake+[source.path]) }
    #expect(throws:(any Error).self) { try Engine.run(bake+[output.path]) }
    #expect(try Data(contentsOf:source) == file)
    #expect(try Data(contentsOf:output) == model)
    #expect(try Engine.run(["rig-info",output.path]).contains("gridOffset"))
}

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

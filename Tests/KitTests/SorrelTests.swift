import Foundation
import simd
import Testing
import CompanionFixtures
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples")
private let sorrel = examples.appendingPathComponent("Sorrel.gltf")

@Test func sorrelChannelCoverageAndOcclusion() throws {
    let rig = try FaceRig(contentsOf:sorrel)
    #expect(rig.summary.targetNames == FaceStyle.channels)
    let doc = try JSONSerialization.jsonObject(with:Data(contentsOf:sorrel)) as! [String:Any]
    let meshes = try #require(doc["meshes"] as? [[String:Any]])
    let extras = try #require(meshes[0]["extras"] as? [String:Any])
    let marks = try #require(extras["landmarks"] as? [String:Int])
    let rest = try rig.posed(Pose())
    var keys = Set<[SIMD3<Float>]>()
    for shape in Shape.allCases {
        var pose = Pose()
        pose[shape] = 1
        let moved = try rig.posed(pose)
        let changes = zip(moved,rest).map { simd_distance($0,$1) }
        #expect(changes.filter { $0>1e-5 }.count >= 6)
        #expect((changes.max() ?? 0)>0.001)
        #expect(keys.insert(moved).inserted)
    }
    #expect(keys.count == 52)
    let top = try #require(marks["upperLip"]), bottom = try #require(marks["lowerLip"])
    var line = Project()
    line.input = try Data(contentsOf:examples.appendingPathComponent("Closures.speech-info.json"))
    let session = try Engine.Session(line)
    for t in [0.08,0.38,1.05,1.49] {
        let pts = try rig.posed(Pose(values:session.pose(at:t/session.duration)))
        #expect(abs(pts[top].y-pts[bottom].y)<0.0001)
    }
    let vowel = try rig.posed(Pose(values:session.pose(at:1.26/session.duration)))
    #expect(vowel[top].y-vowel[bottom].y > 0.15)
    for side in ["Left","Right"] {
        let iris = try #require(marks["pupil"+side])
        let upper = try #require(marks["upperLid"+side]), lower = try #require(marks["lowerLid"+side])
        var blink = Pose()
        blink[side=="Left" ? .eyeBlinkLeft:.eyeBlinkRight] = 1
        let shut = try rig.posed(blink)
        #expect(shut[upper].y < shut[lower].y)
        #expect(shut[iris] == rest[iris])
    }
}

@Test func sorrelRejectsMissingPositionsOrNonTriangleModes() throws {
    typealias Object = [String:Any]
    let raw = try Data(contentsOf:sorrel)
    for kind in 0...2 {
        var doc = try JSONSerialization.jsonObject(with:raw) as! Object
        var meshes = doc["meshes"] as! [Object]
        var primitives = meshes[0]["primitives"] as! [Object]
        var targets = primitives[0]["targets"] as! [Object]
        if kind == 0 { targets[1].removeValue(forKey:"POSITION") }
        if kind == 1 { targets[1]["POSITION"] = 2 } // Index buffer in place of deltas.
        if kind == 2 { primitives[0]["mode"] = 1 }
        primitives[0]["targets"] = targets
        meshes[0]["primitives"] = primitives
        doc["meshes"] = meshes
        let data = try JSONSerialization.data(withJSONObject:doc)
        #expect(throws:StudioError.self) { try FaceRig(data:data) }
    }
}

#if canImport(Metal)
import Metal
import CoreGraphics
import ImageIO

/// Optional offscreen review sheet. The normal test suite writes no images.
private func saveSheet(_ frames: [[UInt32]],name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["FACE_RIG_PREVIEW_DIR"] else { return }
    let columns = 3, width = 512*columns, height = 512*((frames.count+columns-1)/columns)
    var output = [UInt32](repeating:0xff17131b,count:width*height)
    for (id,pixels) in frames.enumerated() {
        for y in 0..<512 {
            let x = (id%columns)*512, offset = ((id/columns)*512+y)*width+x
            for i in 0..<512 {
                let value = pixels[y*512+i]
                output[offset+i] = value & 0xffffff == 0 ? 0xff18202d : value
            }
        }
    }
    let data = output.withUnsafeBytes { Data($0) }
    let provider = try #require(CGDataProvider(data:data as CFData))
    let layout = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue))
    let image = try #require(CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                  bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:layout,
                  provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
    let target = URL(fileURLWithPath:directory).appendingPathComponent(name+".png")
    let buffer = NSMutableData()
    let png = try #require(CGImageDestinationCreateWithData(buffer,"public.png" as CFString,1,nil))
    CGImageDestinationAddImage(png,image,nil)
    #expect(CGImageDestinationFinalize(png))
    try (buffer as Data).write(to:target,options:.withoutOverwriting)
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func sorrelVisibleAnimation() throws {
    let draw = try makeRigRenderer()
    let rig = try FaceRig(contentsOf:examples.appendingPathComponent("Sorrel.gltf"))
    var project = Project()
    project["head"] = 0
    project.input = try Data(contentsOf:examples.appendingPathComponent("Closures.speech-info.json"))
    project["emotion"] = 1
    let session = try Engine.Session(project)
    var images = [[UInt32]]()
    for (time,yaw) in [(0.08,0.0),(0.24,0.0),(1.26,0.0),(0.08,0.58),(0.24,0.58),(1.26,0.58)] {
        let mesh = try session.preview(rig:rig,time:time/session.duration).mesh
        let pixels = try draw(mesh,Float(yaw),1.53)
        let coverage = pixels.filter { $0 & 0xffffff != 0 }.count
        print("Sorrel at \(time), yaw \(yaw), \(coverage) covered pixels")
        #expect(coverage>20_000 && !images.contains(pixels))
        images.append(pixels)
    }
    try saveSheet(images,name:"Line")
    var portraits = [[UInt32]]()
    for (mood,yaw) in [(0,0.0),(2,-0.46),(3,0.0),(5,0.0),(6,0.5),(7,0.0),(8,0.0),(4,-0.61),(11,0.0)] {
        project["emotion"] = Double(mood)
        project["intensity"] = 1
        let mesh = try Engine.Session(project).preview(rig:rig,time:0.5).mesh
        portraits.append(try draw(mesh,Float(yaw),1.55))
    }
    try saveSheet(portraits,name:"Portraits")
    var poses = [[UInt32]]()
    for channels: [Shape] in [[.eyeBlinkLeft,.eyeBlinkRight],[.eyeLookOutLeft,.eyeLookInRight],
                             [.eyeWideLeft,.eyeWideRight,.eyeLookUpLeft,.eyeLookUpRight],
                             [.jawOpen,.tongueOut],[.mouthFunnel,.jawOpen],[.mouthSmileRight,.mouthDimpleRight]] {
        var p = Pose()
        for key in channels { p[key] = 1 }
        poses.append(try draw(rig.mesh(p),0,1.57))
    }
    try saveSheet(poses,name:"Poses")

    let still = try draw(rig.mesh(Pose()),0,1.57)
    func iris(_ pixels:[UInt32],_ range:Range<Int>) -> (count:Int,center:Double) {
        var n=0,total=0
        for y in 195..<259 {
            for x in range {
                let pixel = pixels[y*512+x]
                let r = Int(pixel>>16&255), g = Int(pixel>>8&255), b = Int(pixel&255)
                if r < 90 && g>62 && g-r>27 && b>60 { n += 1; total += x }
            }
        }
        return (n,Double(total)/Double(max(1,n)))
    }
    for window in [164..<246,266..<348] {
        let open = iris(still,window)
        let shut = iris(poses[0],window)
        let looking = iris(poses[1],window)
        print("Iris pixels \(open.count) open, \(shut.count) shut. Horizontal travel \(looking.center-open.center) px.")
        #expect(open.count>100 && shut.count==0)
        #expect(looking.center-open.center>9)
    }
    func cavity(_ pixels:[UInt32]) -> Int {
        var count = 0
        for y in 295..<380 {
            for x in 232..<280 {
                let pixel = pixels[y*512+x]
                // Purple cavity, excluding the red shadow on the lower lip.
                let red = pixel>>16&255, green = pixel>>8&255, blue = pixel&255
                if red < 115 && green < 60 && blue > green+8 { count += 1 }
            }
        }
        return count
    }
    print("Mouth cavity pixels \(cavity(images[0])) closed, \(cavity(images[2])) open.")
    #expect(cavity(images[0])<30 && cavity(images[2])>300)
}

/// Reconstruct the exported animation independently from its float accessor
/// data, including the node's quaternion, then rasterize with the app shader.
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func sorrelAuthoredGazeMatchesPlayback() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:dir) }
    let input = examples.appendingPathComponent("Silent.json")
    let targets = examples.appendingPathComponent("Attention.targets.json")
    let result = dir.appendingPathComponent("Attention.gltf")
    _ = try Engine.run(["bake",input.path,"--emotion","happy","--seed","42","--targets",targets.path,
                        "--rig",sorrel.path,"--out",result.path])
    var project = Project()
    project.input = try Data(contentsOf:input)
    project.gazeTargets = try GazeSnapshot.read(Data(contentsOf:targets))
    let rig = try FaceRig(contentsOf:sorrel), session = try Engine.Session(project)
    try verifySorrelPlayback(Data(contentsOf:result),name:"Attention",keys:[12,24,37,45,63,88]) { time in
        try session.preview(rig:rig,time:time/session.duration).mesh
    }
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func sorrelExportedAnimationMatchesPlayback() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:dir) }
    let input = examples.appendingPathComponent("Closures.speech-info.json")
    let targets = examples.appendingPathComponent("Moving.targets.json")
    let events = examples.appendingPathComponent("Reactions.json")
    let result = dir.appendingPathComponent("Handoff.gltf")
    _ = try Engine.run(["bake",input.path,"--emotion","happy","--seed","42","--targets",targets.path,
                        "--reactions",events.path,"--rig",sorrel.path,"--out",result.path])
    let data = try Data(contentsOf:result)
    var project = Project()
    project.input = try Data(contentsOf:input)
    project["seed"] = 42
    project["emotion"] = 1
    project.reactionCues = try ReactionCue.read(Data(contentsOf:events))
    project.gazeTargets = try GazeSnapshot.read(Data(contentsOf:targets))
    let rig = try FaceRig(contentsOf:sorrel), session = try Engine.Session(project)
    try verifySorrelPlayback(data,name:"Hand-off",keys:[6,17,24,42,66,76]) { time in
        try session.preview(rig:rig,time:time/session.duration).mesh
    }
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func sorrelCaptureExcerptMatchesOriginalPlayback() throws {
    let take = try CaptureImport.read(examples.appendingPathComponent("Held.facecapture"))
    let run = try #require(take.coverage.longest)
    let clip = try take.excerpt(run.frames,rejectHolds:true)
    let rig = try FaceRig(contentsOf:sorrel)
    let data = try rig.animated(clip.track)
    try verifySorrelPlayback(data,name:"Excerpt",keys:[0,16,44,73,132,177]) { seconds in
        let absolute = clip.report.sourceStartSeconds+seconds
        return try take.preview(rig:rig,time:absolute/take.duration).mesh
    }
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
func sorrelCapturedAnimationMatchesPlayback() throws {
    let take = try ImportedCapture(SyntheticFaceCapture.make(seconds:5,audio:false))
    let rig = try FaceRig(contentsOf:sorrel)
    let data = try rig.animated(take.track)
    // Neutral, fast mouth opening, head turns, blink and release.
    try verifySorrelPlayback(data,name:"Capture",keys:[0,94,120,180,252,274]) { time in
        try take.preview(rig:rig,time:time/take.duration).mesh
    }
}

private func verifySorrelPlayback(_ data: Data,name: String,keys: [Int],
                                  liveMesh: (Double) throws -> StudioKit.Mesh) throws {
    let sampler = try animatedChannels(data,node:0)
    let file = try RigFile(data)
    let primitive = file.file.meshes[0].primitives[0]
    let points = try file.points(primitive.attributes["POSITION"]!)
    let colors = try file.points(primitive.attributes["COLOR_0"]!,color:true)
    let indices = try file.triangles(primitive.indices,vertices:points.count)
    let deltas = try primitive.targets!.map { try file.points($0["POSITION"]!) }
    let low = points.reduce(points[0],simd_min),high = points.reduce(points[0],simd_max)
    let center = (high+low)*0.5
    let scale: Float = 1.8/(high-low).max()
    let draw = try makeRigRenderer()
    var frames = [[UInt32]]()
    for frame in keys {
        let time = Double(frame)/60
        let live = try liveMesh(time)
        let q = simd_quatf(vector:SIMD4<Float>(Array(sampler[2][4*frame..<(4*frame+4)])))
        var positions = points
        for k in 0..<52 {
            let w = sampler[1][52*frame+k]
            if w != 0 {
                for i in positions.indices { positions[i] += deltas[k][i]*w }
            }
        }
        positions = positions.map { (q.act($0)-center)*scale }
        var baked = StudioKit.Mesh()
        for i in stride(from:0,to:indices.count,by:3) {
            let a=indices[i], b=indices[i+1], c=indices[i+2]
            baked.triangle(positions[a],positions[b],positions[c],(colors[a]+colors[b]+colors[c])/3)
        }
        let preview = try draw(live,0,1.53), exported = try draw(baked,0,1.53)
        let changed = zip(preview,exported).filter { $0 != $1 }.count
        print("Sorrel \(name) glTF frame \(frame) · \(changed) pixel differences from playback")
        #expect(changed < 32 && !frames.contains(exported))
        frames.append(exported)
    }
    try saveSheet(frames,name:name)
}
#endif

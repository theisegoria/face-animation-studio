import CompanionFixtures
import Foundation
import Testing
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
private let bust = examples.appendingPathComponent("S11.glb")
private let line = examples.appendingPathComponent("Prosody.speech-info.json")

private func performance(reactions: Bool) throws -> Project {
    var p = Project()
    p["seed"] = 42
    p["emotion"] = reactions ? 1 : 0
    p.input = try Data(contentsOf:line)
    if reactions {
        p.gazeTargets = try GazeSnapshot.read(Data(contentsOf:examples.appendingPathComponent("Moving.targets.json")))
        p.reactionCues = try ReactionCue.read(Data(contentsOf:examples.appendingPathComponent("Reactions.json")))
    }
    return p
}

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    return folder
}

/// Read the newly appended time, weight and rotation blocks without using
/// the calibration or looking at the preview samples.
private func animation(_ data: Data) throws -> (times:[Float],weights:[Float],rotations:[Float]) {
    let model = try RigFile(data)
    let values = try model.file.bufferViews.suffix(3).map { view -> [Float] in
        let offset = try #require(view.byteOffset)
        return model.buffers[view.buffer].withUnsafeBytes { bytes in
            stride(from:offset,to:offset+view.byteLength,by:4).map { bytes.loadUnaligned(fromByteOffset:$0,as:Float.self) }
        }
    }
    return (values[0],values[1],values[2])
}

@Test func s11LipContactBoundsMeasuredSeamsWhilePreservingExpression() throws {
    let rig = try FaceRig(contentsOf:bust)
    let fit = try rig.lipCalibration()
    #expect(rig.supportsLipContact)
    for reactions in [false,true] {
        let project = try performance(reactions:reactions)
        let track = try Track(Performer(project))
        let original = try track.encoded()
        let session = try Engine.Session(project)
        var worstRaw = 0.0, worstFit = 0.0, changed = 0
        for (i,row) in track.frames.enumerated() {
            let projected = fit.fit(row)
            let time = track.time(i)/session.duration
            #expect(session.rigPose(fit,at:time,fitLips:false) == row)
            #expect(session.rigPose(fit,at:time,fitLips:true) == projected)
            #expect(projected.indices.allSatisfy { index in
                if index == 26 || index == 41 { return (0...row[index]).contains(projected[index]) }
                return projected[index] == row[index]
            })
            if row[26] == 0 { #expect(projected == row) }
            if row != projected { changed += 1 }
            worstRaw = min(worstRaw,fit.separation(row))
            worstFit = min(worstFit,fit.separation(projected))
        }
        #expect(changed > 30 && changed < track.frames.count)
        #expect(worstRaw < -30 && worstFit > -1)
        #expect(try track.encoded() == original)

        // Check actual posed vertices, independent of the fitted average.
        // Remove only rigid head rotation for a signed local Y measurement.
        for i in [4,23,43,59,65,76,91] {
            var pose = Pose(values:fit.fit(track.frames[i]))
            pose.values[52...54] = [0,0,0]
            let points = try rig.posed(pose)
            let mouth = (points[781].y-points[1368].y)*1000
            switch i {
            case 4,65,91: #expect((-1.15...0.15).contains(mouth))
            case 23: #expect((0.1...1.2).contains(mouth))
            case 76: #expect(mouth > 25)
            default: break
            }
            if pose[.eyeBlinkLeft] > 0.95 {
                #expect(points[15682].y < points[15654].y)
                #expect(points[3429].y < points[3403].y)
            }
        }
        print("S-11 fitted",changed,"of",track.frames.count,"keys, minimum seam in mm",worstRaw,"to",worstFit)
    }
}

@Test func s11LipContactRequiresExactAssetAndExplicitRig() throws {
    var bytes = try Data(contentsOf:bust)
    let label = try #require(bytes.range(of:Data("\"S-11\"".utf8)))
    bytes[label.lowerBound+1] = 88
    let other = try FaceRig(data:bytes)
    #expect(!other.supportsLipContact)
    #expect(other.summary.vertices == 32211 && other.summary.headJoint == 2)
    let project = try performance(reactions:false)
    #expect(throws:StudioError.self) { try Engine.Session(project).preview(rig:other,time:0,fitLips:true) }
    #expect(throws:StudioError.self) { try other.animated(Track(Performer(project)),fitLips:true) }
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let target = folder.appendingPathComponent("Unexpected.glb")
    let grid = examples.appendingPathComponent("RigGrid.gltf")
    for options in [["--lip-contact","fitted"],["--rig",grid.path,"--lip-contact","fitted"],
                    ["--rig",grid.path,"--lip-contact","invalid"],["--lip-contact","source","--lip-contact","source"]] {
        #expect(throws:StudioError.self) { try Engine.run(["bake",line.path]+options+["--out",target.path]) }
        #expect(!FileManager.default.fileExists(atPath:target.path))
    }
}

@Test func s11LipContactExportUsesThePreviewKeysAndLeavesSourceAvailable() throws {
    let rig = try FaceRig(contentsOf:bust)
    let project = try performance(reactions:false)
    let track = try Track(Performer(project))
    let session = try Engine.Session(project)
    let fit = try rig.lipCalibration()
    let raw = try rig.animated(track,binary:true)
    let source = try animation(raw)
    #expect(source.weights == track.frames.flatMap { $0.prefix(52) })
    let gltf = try animation(rig.animated(track,fitLips:true))
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let file = folder.appendingPathComponent("Input.facetrack")
    let output = folder.appendingPathComponent("Fit.glb")
    let original = try track.encoded()
    try original.write(to:file)
    _ = try Engine.run(["convert",file.path,"--lip-contact","fitted","--rig",bust.path,"--out",output.path])
    let bytes = try Data(contentsOf:output)
    let glb = try animation(bytes)
    #expect(glb.weights != source.weights && glb.weights == gltf.weights)
    #expect(glb.times == source.times && glb.rotations == source.rotations)
    #expect(glb.times.last == Float(1.58))
    let expected = track.frames.indices.flatMap { i in
        session.rigPose(fit,at:track.time(i)/session.duration,fitLips:true).prefix(52)
    }
    #expect(glb.weights == expected)
    #expect(try Data(contentsOf:file) == original)
    let direct = folder.appendingPathComponent("Direct.glb")
    _ = try Engine.run(["bake",line.path,"--rig",bust.path,"--lip-contact","fitted","--out",direct.path])
    #expect(try Data(contentsOf:direct) == bytes)
    let plain = folder.appendingPathComponent("Source.glb")
    _ = try Engine.run(["convert",file.path,"--rig",bust.path,"--lip-contact","source","--out",plain.path])
    #expect(try Data(contentsOf:plain) == raw)
}

@Test func s11LipContactRespectsCaptureTrimsAndFitsBeforeInterpolation() throws {
    var capture = try SyntheticFaceCapture.make(seconds:3,audio:false)
    for i in 120...127 {
        capture.frames[i].values[24] = i == 121 ? 1 : 0
        capture.frames[i].values[26] = i == 121 ? 0 : 1
    }
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let bundle = folder.appendingPathComponent("Take.facecapture")
    try capture.write(to:bundle)
    let take = try CaptureImport.read(bundle)
    let original = try take.track.encoded()
    let rig = try FaceRig(contentsOf:bust)
    let calibration = try rig.lipCalibration()
    let excerpt = try take.excerpt(120...127)
    let file = folder.appendingPathComponent("Trim.glb")
    _ = try CaptureCommand.run(["import-capture",bundle.path,"--range","120:127","--rig",bust.path,
                                "--lip-contact","fitted","--out",file.path])
    let export = try animation(Data(contentsOf:file))
    #expect(export.weights == excerpt.track.frames.flatMap { calibration.fit($0).prefix(52) })
    #expect(export.weights[26] < 0.05 && take.track.frames[120][26] > 0.95)
    let time = (take.seconds(at:120)+take.seconds(at:121))/2
    let pose = calibration.sample(seconds:time,duration:take.duration,fitLips:true) { take.track.frames[$0] }
    #expect(abs(pose[26] - (export.weights[26]+export.weights[52+26])/2) < 0.000001)
    #expect(abs(pose[26]-calibration.fit(take.pose(at:time))[26]) > 0.4)
    let preview = try take.preview(rig:rig,time:time/take.duration,fitLips:true)
    let mesh = try rig.mesh(Pose(values:pose))
    #expect(preview.mesh.vertices.map(\.position) == mesh.vertices.map(\.position))
    #expect(try CaptureImport.read(bundle).track.encoded() == original)
    #expect(try take.track.encoded() == original)
}

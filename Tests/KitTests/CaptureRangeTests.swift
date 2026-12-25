import Foundation
import CompanionFixtures
import CompanionFormat
import FaceRuntime
import Testing
@testable import StudioKit

private let fixture = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Held.facecapture")

/// A silent, fully synthetic five-second take. The short interior loss can
/// be interpolated. The long one and both untracked edges require holds.
func rangeFixture() throws -> FaceCapture {
    let source = try SyntheticFaceCapture.make(seconds:5,audio:false)
    var frames = source.frames
    for run in [0...2,91...119,159...161,298...300] {
        for i in run { frames[i].flags = FaceFrame.cameraNormalFlag }
    }
    var studio = source.studio
    studio.prompt = .init(text:"Synthetic timing markers",language:"en",emotion:"neutral")
    let id = try #require(UUID(uuidString:"4FD13539-FD93-5DF7-89D7-7C1D28BBC208"))
    return try FaceCapture(captureId:id,createdAt:Date(timeIntervalSince1970:1_797_120_000),
                           app:source.manifest.app,device:source.manifest.device,clock:source.manifest.clock,
                           notes:"Synthetic tracking and word markers. No face or voice was recorded.",
                           studio:studio,frames:frames,audio:nil,speech:nil,words:[
                            .init(word:"Ready",start:0.25,end:1,confidence:1),
                            .init(word:"Wait",start:1.3,end:2.2,confidence:1),
                            .init(word:"Look",start:2.322,end:2.831,confidence:1),
                            .init(word:"left",start:3.953,end:4.125,confidence:1)])
}

@Test func captureRangeFixtureClassifiesHeldEdgesAndBridgedSamples() throws {
    let raw = try rangeFixture()
    if let destination = ProcessInfo.processInfo.environment["FACE_RANGE_FIXTURE_OUT"] {
        try raw.write(to:URL(fileURLWithPath:destination))
    } else {
        let shipped = try FaceCapture.read(fixture)
        #expect(shipped.studio == raw.studio && shipped.words == raw.words)
        #expect(shipped.frames.map(\.flags) == raw.frames.map(\.flags))
        #expect(shipped.audio == nil && shipped.speech == nil)
    }
    let take = try ImportedCapture(raw)
    let all = try take.rangeReport(take.fullRange)
    #expect(take.report.untrackedFrames == 38 && take.report.gaps.count == 1)
    #expect(take.coverage.held.map(\.frames) == [0...2,91...119,298...300])
    #expect(take.coverage.uninterrupted.map(\.frames) == [3...90,120...297])
    #expect(take.coverage.longest?.frames == 120...297)
    #expect(all.frameCount == 301 && all.directSamples == 263 && all.interpolatedSamples == 3 && all.heldSamples == 35)
    #expect(try take.excerpt(take.fullRange).track.encoded() == take.track.encoded())
    #expect(throws:StudioError.self) { try take.excerpt(take.fullRange,rejectHolds:true) }
    let clip = try take.excerpt(120...297,rejectHolds:true)
    #expect(clip.report.frameCount == 178 && clip.report.durationMicroseconds == 2_950_000)
    #expect(clip.report.heldSamples == 0 && clip.report.interpolatedSamples == 3)
    #expect(clip.track.frames == Array(take.track.frames[120...297]))
    #expect(clip.track.emotion == take.track.emotion && clip.track.seed == 0)
}

@Test func captureRangeBoundsAndFrameClock() throws {
    let take = try ImportedCapture(rangeFixture())
    for first in [0,1,23,74,147] {
        for length in [1,2,3,4,5,6,60,101,150] {
            let clip = try take.excerpt(first...(first+length))
            let data = try clip.track.encoded()
            #expect(try Track(data).frames == Array(take.track.frames[first...(first+length)]))
            let duration = Double(clip.report.durationMicroseconds)/1e6
            #expect(abs(duration-Double(length)/60) < 1e-6)
            var native = face_track()
            var pose = Pose().values
            let equal = data.withUnsafeBytes { bytes -> Bool in
                guard face_open(&native,bytes.baseAddress,bytes.count) == 1 else { return false }
                for i in 0...length {
                    guard face_eval(&native,min(Double(i)/60,duration),&pose) == 1 else { return false }
                    let original = take.track.frames[first+i]
                    if zip(pose,original).contains(where:{ abs($0-$1)>1e-5 }) { return false }
                }
                return true
            }
            #expect(equal)
        }
    }
    #expect(throws:StudioError.self) { try take.excerpt(0...0) }
    #expect(throws:StudioError.self) { try take.excerpt(-1...1) }
    #expect(throws:StudioError.self) { try take.excerpt(123...301) }
    #expect(throws:StudioError.self) { try take.excerpt(0...Int.max) }
}

@Test func captureRangeWordsEncloseTheOriginalTiming() throws {
    let take = try ImportedCapture(rangeFixture())
    let words = try take.wordRange(from:2,through:3)
    #expect(words == 139...248)
    #expect(try take.excerpt(words,rejectHolds:true).report.frameCount == 110)
    #expect(try take.rangeReport(take.wordRange(from:1,through:1)).heldSamples == 29)
    #expect(throws:StudioError.self) { try take.wordRange(from:3,through:2) }
    #expect(throws:StudioError.self) { try take.wordRange(from:0,through:4) }
    var overlap = try rangeFixture()
    overlap.words?[2].end = 4.5
    #expect(try ImportedCapture(overlap).wordRange(from:2,through:3).upperBound == 270)
    overlap.words?[3].end = 6
    #expect(throws:StudioError.self) { try ImportedCapture(overlap).wordRange(from:2,through:3) }
}

@Test func captureRangeRetainsPartialFinalInterval() throws {
    var raw = try rangeFixture()
    raw.frames[300].timestamp -= 0.012
    let take = try ImportedCapture(raw)
    #expect(take.frameCount == 301)
    #expect(take.nearestFrame(to:take.duration-0.001) == 300)
    #expect(take.nearestFrame(to:take.duration-0.004) == 299)
    let previous = take.frameClock.step(from:1,forward:false)
    #expect(previous == take.track.time(299) / take.duration)
    #expect(take.frameClock.step(from:previous,forward:true) == 1)
    let nearEnd = (take.duration-0.001) / take.duration
    #expect(take.frameClock.step(from:nearEnd,forward:false) == previous)
    #expect(take.frameClock.step(from:nearEnd,forward:true) == 1)
    for first in [0,1,2,3,299] {
        let clip = try take.excerpt(first...300)
        let expected = take.duration - Double(first)/60
        #expect(abs(Double(clip.report.durationMicroseconds)/1e6 - expected) < 1e-6)
        #expect(try Track(clip.track.encoded()).frames == Array(take.track.frames[first...300]))
    }
}

@Test func captureRangeCoverageTiesAndNoUsableSpan() throws {
    let only = CaptureCoverage([.held,.source,.held,.interpolated,.held])
    #expect(only.uninterrupted.isEmpty && only.longest == nil)
    let tie = CaptureCoverage([.source,.interpolated,.held,.source,.source])
    #expect(tie.longest?.frames == 0...1)
    let fifty = try ImportedCapture(SyntheticFaceCapture.make(seconds:2,rate:50,audio:false))
    let r = try fifty.rangeReport(fifty.fullRange)
    #expect(r.recordedFrames == 101 && r.fullOutputFrames == 121)
    #expect(r.directSamples == 21 && r.interpolatedSamples == 100 && r.heldSamples == 0)
    var lone = try rangeFixture()
    for i in lone.frames.indices where i != 120 { lone.frames[i].flags = 0 }
    let noSpan = try ImportedCapture(lone)
    #expect(noSpan.coverage.longest == nil)
    #expect(throws:StudioError.self) { try CaptureCommand.range("longest",in:noSpan) }
}

private func rangeScratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    return folder
}

@Test func captureRangeCommandsRoundTripAllExportsWithoutDisclosure() throws {
    let folder = try rangeScratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let capture = try CaptureImport.read(fixture)
    let clip = try capture.excerpt(120...297,rejectHolds:true)
    let review = try CaptureCommand.run(["capture-ranges",fixture.path,"--range","longest"])
    let json = try #require(JSONSerialization.jsonObject(with:Data(review.utf8)) as? [String:Any])
    let selection = try #require(json["selected"] as? [String:Any])
    #expect(selection["first"] as? Int == 120 && selection["last"] as? Int == 297)
    let base = ["import-capture",fixture.path,"--range","longest","--holds","reject","--out"]
    for ext in ["facetrack","json","csv","gltf","glb"] {
        let path = folder.appendingPathComponent("Trim."+ext)
        let text = try CaptureCommand.run(base+[path.path])
        #expect(text.contains("120…297") && text.contains("Wrote 178 frames"))
        let bytes = try Data(contentsOf:path)
        #expect(throws:(any Error).self) { try clip.write(to:path) }
        #expect(try Data(contentsOf:path) == bytes)
        switch ext {
        case "facetrack": #expect(try Track(bytes).frames == clip.track.frames)
        case "json": #expect(try JSONDecoder().decode(Track.self,from:bytes).encoded() == clip.track.encoded())
        case "csv":
            let lines = String(decoding:bytes,as:UTF8.self).split(separator:"\n")
            #expect(lines.count == 179 && lines[1].hasPrefix("0.0,") && lines.last?.hasPrefix("2.95,") == true)
        default:
            #expect(try bytes == clip.track.gltf(binary:ext == "glb"))
        }
        for privateText in [capture.report.prompt,capture.report.captureId,"Ready","Wait","speech24k.wav"] {
            #expect(bytes.range(of:Data(privateText.utf8)) == nil && !review.contains(privateText))
        }
    }
    let words = folder.appendingPathComponent("Words.facetrack")
    _ = try CaptureCommand.run(["import-capture",fixture.path,"--range","words:2:3","--out",words.path])
    #expect(try Track(Data(contentsOf:words)).frames == Array(capture.track.frames[139...248]))
    let rig = fixture.deletingLastPathComponent().appendingPathComponent("Sorrel.gltf")
    let target = folder.appendingPathComponent("TrimRig.gltf")
    _ = try CaptureCommand.run(base+[target.path,"--rig",rig.path])
    let staged = folder.appendingPathComponent("Staged.gltf")
    _ = try Engine.run(["convert",folder.appendingPathComponent("Trim.facetrack").path,"--rig",rig.path,"--out",staged.path])
    let data = try Data(contentsOf:target)
    #expect(try data == Data(contentsOf:staged))
    let channels = try animatedChannels(data,node:0)
    #expect(channels.map(\.count) == [178,178*52,178*4])
    #expect(channels[0].first == 0 && channels[0].last == 2.95)
    #expect(try CaptureImport.read(fixture).track.encoded() == capture.track.encoded())
}

@Test func contestedCaptureExportNeverCopiesOrLinksTheTake() throws {
    let folder = try rangeScratch()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: folder) }
    let project = folder.appendingPathComponent("Scene.faceproject")
    var history = try HistoryTimeline(data: Project().encoded(), tool: Studio.cli)
    history.enable()
    let before = try history.encoded()
    try before.write(to: project)
    let clip = try CaptureImport.read(fixture).excerpt(120...297, rejectHolds: true)
    let other = Data("Already claimed by another export".utf8)
    let missing = folder.appendingPathComponent("Missing")
    for symlink in [false, true] {
        let output = folder.appendingPathComponent(symlink ? "Link.facetrack" : "Claimed.facetrack")
        var attemptedLink = false
        #expect(throws: StudioError.self) {
            try CaptureCommand.publishLinkedExport(to: output) { prepared in
                try clip.write(to: prepared)
                // The path was free during validation and is claimed just before publication.
                if symlink { try manager.createSymbolicLink(at: output, withDestinationURL: missing) }
                else { try other.write(to: output, options: .withoutOverwriting) }
            } attach: {
                attemptedLink = true
                return try CaptureLink.attach(bundle: fixture, toProject: project)
            }
        }
        #expect(!attemptedLink)
        #expect(try Data(contentsOf: project) == before)
        #expect(!manager.fileExists(atPath: folder.appendingPathComponent("captures").path))
        if symlink {
            #expect(try manager.destinationOfSymbolicLink(atPath: output.path) == missing.path)
            #expect(!manager.fileExists(atPath: missing.path))
        } else { #expect(try Data(contentsOf: output) == other) }
    }
    #expect(try manager.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".face-import-") })
}

@Test func captureLinkRollbackPreservesChangedAndReplacedFiles() throws {
    let folder = try rangeScratch()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: folder) }
    let original = Data("original".utf8), changed = Data("modified".utf8)
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    for change in ["none", "replace", "edit"] {
        let output = folder.appendingPathComponent(change + ".facetrack")
        var visible: Data?
        #expect(throws: StudioError.self) {
            try CaptureCommand.publishLinkedExport(to: output) { prepared in
                try original.write(to: prepared)
                try manager.setAttributes([.modificationDate: timestamp], ofItemAtPath: prepared.path)
            } attach: {
                visible = try Data(contentsOf: output)
                if change == "replace" { try changed.write(to: output, options: .atomic) }
                if change == "edit" {
                    let handle = try FileHandle(forWritingTo: output)
                    try handle.write(contentsOf: changed)
                    try handle.close()
                    // Preserve size, timestamp and identity. A digest check must still catch the edit.
                    try manager.setAttributes([.modificationDate: timestamp], ofItemAtPath: output.path)
                }
                throw StudioError("Project link refused.")
            }
        }
        #expect(visible == original)
        if change == "none" { #expect(!manager.fileExists(atPath: output.path)) }
        else { #expect(try Data(contentsOf: output) == changed) }
    }
    #expect(try manager.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".face-import-") })
}

@Test func captureRangeInvalidOrHeldSelectionsCannotLinkOrWrite() throws {
    let folder = try rangeScratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let project = folder.appendingPathComponent("Target.faceproject")
    var history = try HistoryTimeline(data:Project().encoded(),tool:Studio.cli)
    history.enable()
    let bytes = try history.encoded()
    try bytes.write(to:project)
    let output = folder.appendingPathComponent("Invalid.facetrack")
    let args = ["import-capture",fixture.path,"--project",project.path,"--out",output.path]
    let missing = folder.appendingPathComponent("missing/Track.facetrack")
    #expect(throws: (any Error).self) {
        try CaptureCommand.run(Array(args.dropLast()) + [missing.path])
    }
    #expect(try Data(contentsOf: project) == bytes)
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("captures").path))
    for opts in [["--range","-1:90"],["--range","1:1"],["--range","300:301"],["--range","end"],
                 ["--range","1:5:6"],["--range","words:2:1"],["--range","words:0:12"],
                 ["--holds","sometimes"],["--holds","reject"],["--range","91:120","--holds","reject"],
                 ["--range","words:1:2","--holds","reject"],["--range","0:90","--range","longest"]] {
        #expect(throws:StudioError.self) { try CaptureCommand.run(args+opts) }
        #expect(!FileManager.default.fileExists(atPath:output.path))
        #expect(!FileManager.default.fileExists(atPath:folder.appendingPathComponent("captures").path))
        #expect(try Data(contentsOf:project) == bytes)
    }
    _ = try CaptureCommand.run(args+["--range","longest","--holds","reject"])
    let linked = folder.appendingPathComponent("captures/Held.facecapture")
    #expect(try FaceCapture.read(linked) == FaceCapture.read(fixture))
    #expect(try Track(Data(contentsOf:output)).frames.count == 178)
}

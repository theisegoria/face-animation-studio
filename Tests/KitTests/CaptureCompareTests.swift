import Foundation
import Testing
import CompanionFormat
import CompanionFixtures
@testable import StudioKit

private func delayed(_ track: Track, frames shift: Int) -> Track {
    let rows = track.frames.indices.map { track.frames[max(0, min(track.frames.count - 1, $0 - shift))] }
    return Track(captured: rows, durationMicroseconds: track.durationMicroseconds, emotion: track.emotion)
}

/// The only movement is in the final, possibly shortened, frame interval.
private func lastExpression(_ microseconds: Int, active: Bool) -> Track {
    var pose = Pose()
    pose.values[57] = 1
    pose.values[60] = 1
    var rows = Array(repeating:pose.values,count:(microseconds*60+999_999)/1_000_000)
    if active {
        pose[.jawOpen] = 1
        pose[.browInnerUp] = 0.25
        pose[.eyeBlinkLeft] = 0.75
        pose.values[52] = 0.5
        for i in [55,58] {
            pose.values[i] = 0.6
            pose.values[i+2] = 0.8
        }
    }
    rows.append(pose.values)
    return Track(captured:rows,durationMicroseconds:microseconds,emotion:"neutral")
}

@Test func referenceScoresTheFinalKeyOnceAcrossAllFiveGroups() throws {
    for micros in [1_000_000,1_000_001,1_005_000,1_016_666] {
        let still = lastExpression(micros,active:false)
        let moved = try Track(lastExpression(micros,active:true).encoded())
        let comparison = try CaptureCompare.compare(capture:still,bake:moved)
        let n = Double(still.frames.count)
        #expect(abs(comparison.jawMouth - 1/sqrt(27*n)) < 1e-10)
        #expect(abs(comparison.brows - 0.25/sqrt(5*n)) < 1e-10)
        #expect(abs(comparison.eyesLids - 0.75/sqrt(14*n)) < 1e-10)
        #expect(abs(comparison.head - 0.5/sqrt(3*n)) < 1e-10)
        let gaze = atan2(0.6,0.8)*180 / Double.pi
        #expect(abs(comparison.gazeDegrees - gaze/sqrt(n)) < 1e-5)
    }
}

@Test func referenceUsesTheRealOverlapForPartialKeysAndQuarterFrameOffsets() throws {
    let short = lastExpression(1_005_000,active:false)
    let long = lastExpression(1_010_000,active:true)
    for (a,b) in [(short,long),(long,short)] {
        let comparison = try CaptureCompare.compare(capture:a,bake:b)
        #expect(comparison.compared == 1.005)
        #expect(abs(comparison.jawMouth - 0.5/sqrt(62.0*27)) < 1e-8)
    }
    // At +1/240 s the take's last pose lands 5/6 of the way through
    // the bake's final 5 ms. Reversing the offset exchanges the two tracks.
    let one = lastExpression(1_000_000,active:false)
    let extra = lastExpression(1_005_000,active:true)
    let target = (5.0/6)/sqrt(61.0*27)
    let later = CaptureCompare.jawError(one,extra,offset:CaptureCompare.step)
    let earlier = CaptureCompare.jawError(extra,one,offset:-CaptureCompare.step)
    #expect(abs(later-target) < 1e-8 && abs(earlier-target) < 1e-8)

    // All offsets tie on still poses. A single shared instant has no duration.
    let tied = try CaptureCompare.compare(capture:short,bake:one)
    #expect(tied.offset == 0 && tied.jawMouthAtOffset == 0)
    let tiny = try Track(lastExpression(1,active:true).encoded())
    #expect(tiny.frames.count == 2)
    #expect(tiny.sampled(at:0.0000005)[Shape.jawOpen.rawValue] == 0.5)
    for sign in [-1.0,1.0] {
        for magnitude in [0.000001,CaptureCompare.step] {
            #expect(CaptureCompare.jawError(tiny,tiny,offset:sign*magnitude) == .infinity)
        }
        #expect(CaptureCompare.jawError(tiny,tiny,offset:sign*0.0000005).isFinite)
    }
}

@Test func aCaptureComparedWithItselfHasNoErrorAndNoOffset() throws {
    let track = try CaptureImport.convert(SyntheticFaceCapture.make()).track
    let result = try CaptureCompare.compare(capture: track, bake: track)
    #expect(result.jawMouth == 0 && result.brows == 0 && result.eyesLids == 0 && result.head == 0 && result.gazeDegrees == 0)
    #expect(result.offset == 0 && result.jawMouthAtOffset == 0 && result.compared == 10)
    #expect(result.lines.last == "Offset: +0 ms (the bake is in step with the capture), jaw and mouth RMS there 0.0000")
}

@Test func aFiveFrameShiftIsReportedAsEightyThreeMilliseconds() throws {
    let track = try CaptureImport.convert(SyntheticFaceCapture.make()).track
    for (shift, expected) in [(5, 5.0 / 60), (-5, -5.0 / 60), (2, 2.0 / 60), (12, 0.2)] {
        let result = try CaptureCompare.compare(capture: track, bake: delayed(track, frames: shift))
        print("shift \(shift) frames: offset \(result.offset * 1000) ms, jaw RMS \(result.jawMouth) → \(result.jawMouthAtOffset)")
        #expect(abs(result.offset - expected) <= 0.017, "a \(shift)-frame shift was reported as \(result.offset * 1000) ms")
        #expect(result.jawMouth > 0.02 && result.jawMouthAtOffset < result.jawMouth * 0.1)
    }
    let late = try CaptureCompare.compare(capture: track, bake: delayed(track, frames: 5))
    #expect(abs(late.offset * 1000 - 83) <= 17 && late.lines.last?.hasPrefix("Offset: +83 ms (the bake is late)") == true)
    #expect(late.head > 0.001 && late.gazeDegrees > 0.1 && late.brows == 0)
}

@Test func groupsMeasureWhatTheyName() throws {
    let track = try CaptureImport.convert(SyntheticFaceCapture.make(seconds: 2, audio: false)).track
    #expect(CaptureCompare.jawMouthSlots.count == 27 && CaptureCompare.browSlots.count == 5 && CaptureCompare.eyeSlots.count == 14)
    var rows = track.frames
    for index in rows.indices {
        rows[index][Track.names.firstIndex(of: "browInnerUp") ?? 0] = 0.5
        rows[index][52] += 0.03
        // Both eyes turned 2° further about the vertical axis.
        for eye in [55, 58] {
            let x = Double(rows[index][eye]), z = Double(rows[index][eye+2]), a = 2 * Double.pi / 180
            rows[index][eye] = Float(x * cos(a) + z * sin(a)); rows[index][eye+2] = Float(z * cos(a) - x * sin(a))
        }
    }
    let other = Track(captured: rows, durationMicroseconds: track.durationMicroseconds, emotion: "neutral")
    let result = try CaptureCompare.compare(capture: track, bake: other)
    #expect(abs(result.brows - 0.5 / 5.0.squareRoot()) < 1e-6 && abs(result.head - 0.03 / 3.0.squareRoot()) < 1e-6)
    // A turn about the vertical axis moves a raised or lowered eye slightly less than the turn itself.
    #expect(result.gazeDegrees <= 2.0001 && result.gazeDegrees > 1.98, "gaze \(result.gazeDegrees)")
    #expect(result.jawMouth == 0 && result.eyesLids == 0 && result.offset == 0, "\(result)")
    let short = try CaptureImport.convert(SyntheticFaceCapture.make(seconds: 0.4, audio: false)).track
    #expect(throws: StudioError.self) { try CaptureCompare.compare(capture: short, bake: track) }
}

@Test func commandComparesABakeAndWritesBenchRecords() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("capture-compare-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("Line.facecapture")
    try SyntheticFaceCapture.make().write(to: bundle)
    let own = folder.appendingPathComponent("own.facetrack"), history = folder.appendingPathComponent("bench/history.jsonl")
    _ = try CaptureCommand.run(["import-capture", bundle.path, "--out", own.path])
    let same = try CaptureCommand.run(["compare-capture", bundle.path, "--track", own.path, "--out", history.path])
    #expect(same.contains("Jaw and mouth RMS: 0.0000") && same.contains("Offset: +0 ms"))
    #expect(same.hasSuffix("7 records · gate capture-compare · history.jsonl"))

    // A real bake of the example line: different motion, so every group reports a finite, non-zero distance.
    let speech = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Closures.speech-info.json")
    let baked = try CaptureCommand.run(["compare-capture", bundle.path, "--speech", speech.path, "--seed", "7", "--out", history.path])
    print(baked)
    #expect(baked.contains("Compared ") && !baked.contains("nan") && !baked.contains("Jaw and mouth RMS: 0.0000"))

    let records = try StudioBench.read(Data(contentsOf: history))
    #expect(records.count == 14 && records.allSatisfy { $0.gate == "capture-compare" && $0.format == "studio.bench" && $0.better == "lower" })
    #expect(records.prefix(7).map(\.metric) == ["jawMouthRMS", "browsRMS", "eyesLidsRMS", "headRMS", "gazeRMS", "absoluteOffset", "jawMouthRMSAtOffset"])
    #expect(records.prefix(7).allSatisfy { $0.value == 0 }, "\(records.prefix(7).map(\.value))")
    #expect(records[7].seed == 7 && records[7].value > 0)
    #expect(Set(records.map(\.runID)).count == 2)
    // The bench report reads the same history.
    let board = try StudioBench.run(["report", history.path, "--out", folder.appendingPathComponent("board").path])
    #expect(board.hasPrefix("14 records"))

    #expect(throws: StudioError.self) { try CaptureCommand.run(["compare-capture", bundle.path]) }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["compare-capture", bundle.path, "--track", own.path, "--speech", speech.path]) }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["compare-capture", bundle.path, "--track", own.path, "--out", folder.appendingPathComponent("x.txt").path]) }
    try Data("{broken".utf8).write(to: history)
    #expect(throws: (any Error).self) { try CaptureCommand.run(["compare-capture", bundle.path, "--track", own.path, "--out", history.path]) }
    #expect(try Data(contentsOf: history) == Data("{broken".utf8))
}

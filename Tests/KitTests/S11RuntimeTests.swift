import CryptoKit
import FaceRuntime
import Foundation
import Testing
@testable import StudioKit

private let contactExamples = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")

private struct ProfileFixture {
    let rig: FaceRig
    let model: Data
    let bytes: Data
    let native: S11Contact

    init() throws {
        model = try Data(contentsOf:contactExamples.appendingPathComponent("S11.glb"))
        rig = try FaceRig(data:model)
        native = try rig.contactCalibration()
        bytes = try native.portable(rig.summary)
    }

    func bind(_ result: inout face_s11_profile, profile: Data? = nil, mesh: Data? = nil,
              names: [String]? = nil) -> face_s11_status {
        let copies = (names ?? rig.summary.targetNames).map { strdup($0) }
        defer { for name in copies { free(name) } }
        let strings = copies.map { UnsafePointer<CChar>($0) }
        return (profile ?? bytes).withUnsafeBytes { data in
            (mesh ?? model).withUnsafeBytes { source in
                face_s11_open(&result,data.baseAddress,data.count,source.baseAddress,source.count,strings,strings.count)
            }
        }
    }
}

@Test func s11PortableProfilePinsLayoutAttributionAndSource() throws {
    let fixture = try ProfileFixture()
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:directory,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:directory) }
    let profile = directory.appendingPathComponent("S11.facefit")
    let command = ["contact-profile",contactExamples.appendingPathComponent("S11.glb").path,"--out",profile.path]
    _ = try Engine.run(command)
    #expect(try Data(contentsOf:profile) == fixture.bytes)
    let hash = SHA256.hash(data:fixture.bytes).map { String(format:"%02x",$0) }.joined()
    #expect(hash == "3ec4202626fcd1fbfc2ce5d8a548b1ada7db4be0ef0c270ce39f3264defe9e90")
    #expect(fixture.bytes.count == 1972 && fixture.bytes.starts(with:"FS11".utf8))
    #expect(Array(fixture.bytes[40..<72]) == Array(SHA256.hash(data:fixture.model)))
    #expect(Array(fixture.bytes[72..<124]) == (0..<52).map { UInt8($0) })
    let credit = String(decoding:fixture.bytes.dropFirst(1400),as:UTF8.self)
    #expect(credit.contains("FaceNinja") && credit.contains("https://creativecommons.org/licenses/by/4.0/"))
    #expect(credit.contains("4b3804cf57f69fdeacd3a73899f26d7bddda4155") && credit.contains("adapted"))
    #expect(throws:StudioError.self) { try Engine.run(command) }
    #expect(throws:StudioError.self) { try Engine.run(command+["--blink-contact","fitted"]) }
    #expect(throws:StudioError.self) { try fixture.rig.exportContactProfile(to:directory.appendingPathComponent("new.glb")) }
    let wrong = try FaceRig(contentsOf:contactExamples.appendingPathComponent("RigGrid.gltf"))
    let other = directory.appendingPathComponent("Other.facefit")
    #expect(throws:StudioError.self) { try wrong.exportContactProfile(to:other) }
    #expect(!fm.fileExists(atPath:other.path))
    #expect(try Data(contentsOf:profile) == fixture.bytes)
    var opened = face_s11_profile()
    #expect(fixture.bind(&opened) == FACE_S11_OK)
    for offset in [0,12,40,72,125,128,552,976,1399,1400,1971] {
        var bad = fixture.bytes
        bad[offset] ^= 1
        #expect(fixture.bind(&opened,profile:bad) == FACE_S11_INVALID_PROFILE)
        #expect(opened.version == 0 && opened.map.count == 0)
    }
    #expect(fixture.bind(&opened,profile:fixture.bytes.dropLast()) == FACE_S11_INVALID_PROFILE)
    #expect(fixture.bind(&opened,profile:fixture.bytes+Data([0])) == FACE_S11_INVALID_PROFILE)
    var changed = fixture.model
    changed[changed.count-1] ^= 1
    #expect(fixture.bind(&opened,mesh:changed) == FACE_S11_WRONG_RIG)
    var names = fixture.rig.summary.targetNames
    names.swapAt(8,9)
    #expect(fixture.bind(&opened,names:names) == FACE_S11_WRONG_TARGETS)
    names[8] = names[9]
    #expect(fixture.bind(&opened,names:names) == FACE_S11_WRONG_TARGETS)
}

@Test func s11PortableLiveKeysPreserveNeutralAndRejectInvalidWeights() throws {
    let fixture = try ProfileFixture()
    var profile = face_s11_profile()
    #expect(fixture.bind(&profile) == FACE_S11_OK)
    var rows = [[Float](repeating:0,count:52),[Float](repeating:1,count:52)]
    for channel in 0..<52 {
        var one = rows[0]
        one[channel] = 1
        rows.append(one)
    }
    for b: Float in [0,0.45,Float(0.45).nextUp,0.46,0.7,0.95,1] {
        var row = rows[0]
        for i in [16,17,12,15,20,21,26,39,41] { row[i] = 1 }
        row[8] = b
        row[9] = 1-b
        rows.append(row)
    }
    var random: UInt32 = 471
    for _ in 0..<512 {
        rows.append((0..<52).map { _ in
            random = random &* 1664525 &+ 1013904223
            return Float(random>>8)/16_777_215
        })
    }
    var worst: Float = 0
    for (index,option) in [S11Fit.source,S11Fit(lips:true),S11Fit(blinks:true),.fitted].enumerated() {
        for row in rows {
            let expected = fixture.native.fit(row,using:option)
            var output = [Float](repeating:-1,count:52)
            let status = face_s11_fit_weights(&profile,UInt32(index),row,52,&output,52)
            #expect(status == FACE_S11_OK)
            for i in 0..<52 {
                worst = max(worst,abs(output[i]-expected[i]))
                if ![6,7,18,19,20,21,26,41].contains(i) { try #require(output[i] == row[i]) }
            }
            if row == rows[0] { #expect(output == row) }
        }
    }
    #expect(worst <= 1e-6)
    print("S-11 live keys",rows.count*4,"maximum absolute error",worst)
    let sentinel = [Float](repeating:-1,count:52)
    var output = sentinel
    for bad: Float in [-1,1.01,.nan,.infinity,-.infinity] {
        var row = rows[0]
        row[51] = bad
        #expect(face_s11_fit_weights(&profile,3,row,52,&output,52) == FACE_S11_INVALID_POSE)
        #expect(output == sentinel)
    }
    #expect(face_s11_fit_weights(&profile,4,rows[0],52,&output,52) == FACE_S11_INVALID_OPTIONS)
    #expect(face_s11_fit_weights(&profile,3,rows[0],51,&output,52) == FACE_S11_INVALID_ARGUMENT)
    #expect(face_s11_fit_weights(&profile,3,rows[0],52,&output,51) == FACE_S11_INVALID_ARGUMENT)
    #expect(output == sentinel)
}

@Test func s11RuntimeMatchesNativeKeysBeforeInterpolation() throws {
    let fixture = try ProfileFixture()
    var profile = face_s11_profile()
    #expect(fixture.bind(&profile) == FACE_S11_OK)
    var p = Project()
    p.input = try Data(contentsOf:contactExamples.appendingPathComponent("Prosody.speech-info.json"))
    p["seed"] = 42
    p["emotion"] = 4
    var worst: Float = 0, postFitDifference: Float = 0
    var checked = 0
    for version in 1...3 {
        if version == 2 {
            p.gazeTargets = try GazeSnapshot.read(Data(contentsOf:contactExamples.appendingPathComponent("Moving.targets.json")))
            p.reactionCues = try ReactionCue.read(Data(contentsOf:contactExamples.appendingPathComponent("Reactions.json")))
        }
        if version == 3 {
            let text = try String(contentsOf:contactExamples.appendingPathComponent("Arc.txt"),encoding:.utf8)
            p.emotionText = EmotionText(text)
            p.language = "en"
        }
        let track = try Track(Performer(p))
        #expect(track.schemaVersion == version && track.frames.count == 96)
        let bytes = try track.encoded()
        let duration = Double(track.durationMicroseconds)/1e6
        try bytes.withUnsafeBytes { raw in
            var clip = face_track()
            try #require(face_open(&clip,raw.baseAddress,raw.count) == 1)
            var times: [Double] = [-1,duration,duration.nextDown,duration+1]
            for i in 0..<(track.frames.count-1) {
                let start = track.time(i), delta = track.time(i+1)-start
                times += [start,start.nextDown,start.nextUp,start+0.25*delta,start+0.5*delta,start+0.75*delta]
            }
            for (mode,option) in [S11Fit.source,S11Fit(lips:true),S11Fit(blinks:true),.fitted].enumerated() {
                for t in times {
                    let expected = fixture.native.sample(seconds:t,duration:duration,fit:option) { track.frames[$0] }
                    var original = [Float](repeating:0,count:61), output = original
                    try #require(face_eval(&clip,t,&original) == 1)
                    let status = face_s11_eval(&profile,UInt32(mode),&clip,t,&output,61)
                    try #require(status == FACE_S11_OK && output[52...] == original[52...])
                    if mode == 0 { try #require(original == output) }
                    let lateFit = fixture.native.fit(original,using:option)
                    for i in 0..<52 {
                        worst = max(worst,abs(expected[i]-output[i]))
                        postFitDifference = max(postFitDifference,abs(lateFit[i]-output[i]))
                    }
                    for i in 52..<61 { worst = max(worst,abs(expected[i]-output[i])) }
                    checked += 1
                }
            }
            for invalid: Double in [.nan,.infinity,-.infinity] {
                var sentinel = [Float](repeating:-1,count:61)
                #expect(face_s11_eval(&profile,3,&clip,invalid,&sentinel,61) == FACE_S11_INVALID_ARGUMENT)
                #expect(sentinel.allSatisfy { $0 == -1 })
            }
        }
        #expect(try track.encoded() == bytes)
    }
    print("S-11 track checks",checked,"maximum error",worst,"late-fit error",postFitDifference)
    #expect(worst <= 1e-6)
    #expect(postFitDifference > 0.01)
}

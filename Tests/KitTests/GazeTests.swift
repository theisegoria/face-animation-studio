import Foundation
import Testing
import FaceRuntime
@testable import StudioKit

private let rad = Double.pi / 180
private func gazeYaw(_ p: [Float]) -> Double {
    let x = Double(p[55]+p[58]), z = Double(p[57]+p[60])
    return (atan2(x,z) + Double(p[53]))/rad
}

@Test func pursuitAndHeadCompensation() throws {
    for rotating in [false,true] {
        var controller = try GazeController(seed: 19)
        var worst = 0.0
        for i in 0...120 {
            let time = Double(i)/60
            let yaw = rotating ? 0 : -15+time*20
            let head = rotating ? 20*sin(2*Double.pi*time) : 0
            let point = SIMD3<Double>(10*sin(yaw*rad),0,10*cos(yaw*rad))
            try controller.set(.init(time:time, targets:[.init(id:1,position:point)],
                                     head:.init(rotation:[0,head*rad,0])))
            var p = Pose().values
            try controller.step(seconds:i == 0 ? 0 : 1.0/60, pose:&p)
            if i >= 18 { worst = max(worst, abs(gazeYaw(p)-yaw)) }
        }
        print("Head compensation \(rotating) · worst error \(worst)°")
        #expect(worst < 1)
    }
}

@Test func saccadeCurveAndRecruitment() throws {
    let style = GazeSettings()
    var maxError = 0.0
    for degree in 2...30 {
        var controller = try GazeController(seed: 42)
        let angle = Double(degree)*rad
        try controller.set(.init(time:0,targets:[.init(id:1,position:[100*sin(angle),0,100*cos(angle)])]))
        var peak = 0.0, previous = 0.0
        var p = Pose().values
        for i in 0...400 {
            try controller.step(seconds:i == 0 ? 0 : 0.001, pose:&p)
            let yaw = gazeYaw(p)
            peak = max(peak,(yaw-previous)*1000)
            previous = yaw
            if i == 60 { #expect(p[53] == 0) }
        }
        maxError = max(maxError,abs(peak/style.peak(degrees:Double(degree))-1))
        #expect((p[53] > 0) == (degree > 20))
    }
    print("Saccade peak worst relative error \(maxError)")
    #expect(maxError < 0.05)
}

@Test func attentionLimitsAndReleases() throws {
    var ctrl = try GazeController(seed: 7)
    let near = GazeTarget(id:1,position:[0,0.03,0.25])
    let behind = GazeTarget(id:2,position:[0.01,0,-3],salience:0.3)
    try ctrl.set(.init(time:0,targets:[behind,near]))
    var p = Pose().values
    try ctrl.step(seconds:0.2,pose:&p)
    #expect(ctrl.attendedID == 1)
    #expect(p[55] < -0.1 && p[58] > 0.1 && p[20] > 0)
    try ctrl.set(.init(time:0.2,targets:[behind]))
    for _ in 0..<120 {
        p = Pose().values
        try ctrl.step(seconds:1.0/60,pose:&p)
        #expect(ctrl.attendedID == 2)
        #expect(p[57] >= Float(cos(35*rad))-0.00001 && p[60] >= Float(cos(35*rad))-0.00001)
    }
    #expect(p[53] > 1)
    try ctrl.set(.init(time:2.2,targets:[]))
    p = Pose().values
    try ctrl.step(seconds:0.01,pose:&p)
    #expect(ctrl.attendedID == nil && p == Pose().values)
    #expect(throws: StudioError.self) { try ctrl.set(.init(time:0,targets:[near,near])) }
    #expect(throws: StudioError.self) { try ctrl.set(.init(time:0,targets:Array(repeating:near,count:9))) }
}

@Test func movingTrackAndVersionCompatibility() throws {
    var p = Project()
    p.input = try JSONEncoder().encode(Speech(duration:2,visemes:[],phonemeTrack:[]))
    let legacy = try Track(Performer(p))
    p.gazeTargets = [.init(time:0,targets:[.init(id:1,position:[0,0,2])])]
    #expect(try Track(Performer(p)).frames == legacy.frames)
    p.gazeTargets = GazeSnapshot.demo
    p.gazeSettings = .init()
    let style = try FaceStyle(project:p).encoded()
    #expect(try FaceStyle.applying(style,to:Project()).gazeSettings == p.gazeSettings)
    #expect(try Project.read(p.encoded()) == p)
    let track = try Track(Performer(p))
    let data = try track.encoded()
    #expect(track.schemaVersion == 2 && track.gazeTargets == true)
    #expect(track.frames[50] != legacy.frames[50] && track.frames[118] == legacy.frames[118])
    #expect(try Track(Performer(p)).encoded() == data)
    #expect(try Track(data).encoded() == data)
    #expect(try JSONDecoder().decode(Track.self,from:JSONEncoder().encode(track)).encoded() == data)
    data.withUnsafeBytes { bytes in
        var f = face_track()
        var out = Pose().values
        #expect(face_open(&f,bytes.baseAddress,bytes.count) == 1)
        #expect(face_eval(&f,0.5,&out) == 1)
        #expect(abs(out[55]-track.frames[30][55]) < 0.00001)
    }
    for i in [4,20,32,36,40] {
        var corrupt = data
        corrupt[i] = 255
        #expect(throws: StudioError.self) { try Track(corrupt) }
    }
    #expect(throws: StudioError.self) { try Track(data.prefix(35)) }
    p.gazeSettings = nil
    p.gazeTargets = nil
    #expect(p.version == 1)
    #expect(try Track(Performer(p)).encoded() == legacy.encoded())
}

@Test func seededGlancesVelocityAndDwell() throws {
    func attended(_ seed: UInt32) throws -> [UInt32] {
        var style = GazeSettings()
        style.dwell = 0.2
        style.glanceProbability = 1
        var c = try GazeController(seed:seed,settings:style)
        try c.set(.init(time:0,targets:[
            .init(id:1,position:[0,0,2],velocity:[0.4,0,0]),
            .init(id:2,position:[1,0,2],salience:0.3),
            .init(id:3,position:[-1,0,2],salience:0.4)
        ]))
        var result: [UInt32] = []
        for i in 0..<180 {
            var p = Pose().values
            try c.step(seconds:1.0/60,pose:&p)
            if i == 6 { #expect(gazeYaw(p) > 0.9) }
            result.append(c.attendedID ?? 0)
        }
        return result
    }
    let sequence = try attended(42)
    #expect(sequence.prefix(9).allSatisfy { $0 == 1 })
    #expect(Set(sequence).count > 1)
    #expect(try sequence == attended(42))
    #expect(try sequence != attended(43))
}

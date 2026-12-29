import Foundation
import simd

typealias Point = SIMD3<Float>

/// The preview and glTF exporter use the same fixed-topology parametric mask.
struct Mask {
    var points: [Point] = []
    var colors: [Point] = []

    private static func eyelid(_ p: Pose, left: Bool) -> (blink: Float, contracted: Float, height: Float) {
        let blink = 1 - 0.93 * p[left ? .eyeBlinkLeft : .eyeBlinkRight]
        let contracted = blink * (1 - 0.48 * p[left ? .eyeSquintLeft : .eyeSquintRight])
        let height = contracted * (1 + 0.38 * p[left ? .eyeWideLeft : .eyeWideRight])
        return (blink,contracted,height)
    }

    /// glTF adds isolated morphs. Bake interactions into their keys first.
    static func linearWeights(_ row: [Float]) -> ArraySlice<Float> {
        var pose = Pose(values:row)
        let close = pose[.mouthClose]
        let opening = 1 - close
        pose[.jawOpen] *= opening
        // Upper-up both raises the lips and opens the gap. Closure removes
        // only the gap, so transfer the remaining lift to the shrug target.
        pose[.mouthShrugUpper] += close * (pose[.mouthUpperUpLeft] + pose[.mouthUpperUpRight])
        pose[.mouthUpperUpLeft] *= opening
        pose[.mouthUpperUpRight] *= opening
        pose[.mouthLowerDownLeft] *= opening
        pose[.mouthLowerDownRight] *= opening
        for left in [true,false] {
            let lid = eyelid(pose,left:left)
            pose[left ? .eyeSquintLeft : .eyeSquintRight] *= lid.blink
            pose[left ? .eyeWideLeft : .eyeWideRight] *= lid.contracted
            // Vertical gaze moves the iris by a fraction of the open lid.
            let up: Shape = left ? .eyeLookUpLeft : .eyeLookUpRight
            let down: Shape = left ? .eyeLookDownLeft : .eyeLookDownRight
            pose[up] *= lid.height
            pose[down] *= lid.height
        }
        return pose.values.prefix(Shape.allCases.count)
    }

    init(_ p: Pose) {
        let skin = Point(0.90, 0.62, 0.47)
        let ink = Point(0.085, 0.043, 0.055)
        let lip = Point(0.70, 0.20, 0.24)
        let white = Point(0.99, 0.96, 0.9)
        let jaw = p[.jawOpen] * (1 - p[.mouthClose])
        let shift = (p[.jawLeft] - p[.jawRight]) * 0.08
        let lower = p[.mouthLowerDownLeft] + p[.mouthLowerDownRight]
        let upper = p[.mouthUpperUpLeft] + p[.mouthUpperUpRight]
        let puff = p[.cheekPuff]
        func radius(_ y: Float) -> Float {
            let taper = min(1, max(0, -y))
            let t = (y-0.055)/0.88
            return 0.70 * sqrt(max(0, 1-t*t)) * (1 - 0.24*taper)
        }
        func vertex(_ x: Float, _ y: Float, _ lift: Float = 0, _ back: Bool = false) -> Point {
            let radius = radius(y)
            let z = sqrt(max(0, radius*radius - x*x)) * 0.91
            let chin = min(1, max(0, (-y-0.29) * 1.9))
            let cheek = exp(-22 * (y+0.16) * (y+0.16)) * abs(x)
            let nostril = x > 0 ? p[.noseSneerLeft] : p[.noseSneerRight]
            let nose = exp(-90*x*x - 22*(y+0.08)*(y+0.08))
            let depth = (back ? -z : z + nose*0.145 + puff*cheek*0.20) + lift + chin*p[.jawForward]*0.04
            return Point(x + shift*chin, y - chin*jaw*0.17 + nose*nostril*0.04, depth)
        }
        func triangle(_ a: Point, _ b: Point, _ c: Point, _ color: Point) {
            points += [a,b,c]
            colors += [color,color,color]
        }
        func oval(_ x: Float, _ y: Float, _ rx: Float, _ ry: Float, _ depth: Float, _ color: Point) {
            let center = vertex(x,y,depth)
            for i in 0..<20 {
                let a = Float(i) * .pi/10, b = Float(i+1) * .pi/10
                triangle(center, vertex(x+rx*cos(a),y+ry*sin(a),depth),
                         vertex(x+rx*cos(b),y+ry*sin(b),depth),color)
            }
        }
        func strip(_ f: (Float) -> (Point,Point), _ color: Point) {
            var prior = f(-1)
            for i in 1...20 {
                let next = f(Float(i)/10 - 1)
                triangle(prior.0, next.0, next.1, color)
                triangle(prior.0, next.1, prior.1, color)
                prior = next
            }
        }
        func maskPoint(_ row: Int, _ col: Int) -> Point {
            let y = sin((Float(row)/24-0.5) * .pi) * 0.88 + 0.055
            let a = Float(col) * .pi/16
            return vertex(radius(y)*sin(a), y, 0, cos(a) < 0)
        }
        for row in 0..<24 {
            for col in 0..<32 {
                let a = maskPoint(row, col), b = maskPoint(row, col+1)
                let c = maskPoint(row+1, col+1), d = maskPoint(row+1, col)
                let tint = skin * (0.86 + 0.14 * Float(row)/24)
                if row > 0 { triangle(a,b,c,tint) }
                if row < 23 { triangle(a,c,d,tint) }
            }
        }
        for left in [true, false] {
            let sign: Float = left ? 1 : -1
            let x = 0.275 * sign
            let cheek = p[left ? .cheekSquintLeft : .cheekSquintRight]
            let y: Float = 0.145 + 0.027 * cheek
            let h = 0.095 * Self.eyelid(p,left:left).height
            let dx = sign * 0.085 * (p[left ? .eyeLookOutLeft : .eyeLookOutRight] - p[left ? .eyeLookInLeft : .eyeLookInRight])
            let dy = h * 0.44 * (p[left ? .eyeLookUpLeft : .eyeLookUpRight] - p[left ? .eyeLookDownLeft : .eyeLookDownRight])
            oval(x,y,0.156,h+0.014,0.024,ink)
            oval(x,y,0.151,h,0.033,white)
            oval(x+dx,y+dy,0.072,h*0.83,0.046,Point(0.055,0.31,0.32))
            oval(x+dx,y+dy,0.039,h*0.55,0.057,ink)
            oval(x+dx-0.019,y+dy+h*0.28,0.014,h*0.15,0.063,white)
            let down = p[left ? .browDownLeft : .browDownRight]
            let outer = p[left ? .browOuterUpLeft : .browOuterUpRight]
            strip({ u in
                let inner = (1 - sign*u)/2
                let height = inner * (p[.browInnerUp]*0.115-down*0.088) + (1-inner)*outer*0.12
                let v: Float = 0.345 + height - u*u*0.058
                let xx = x + u * 0.174
                return (vertex(xx,v,0.031),vertex(xx,v+0.016+0.028*inner,0.031))
            }, ink)
            oval(0.069*sign,-0.141,0.024,0.012,0.026,Point(0.31,0.11,0.08))
        }
        let width: Float = 0.227 - p[.mouthPucker]*0.078 - p[.mouthFunnel]*0.042
        let centerX = (p[.mouthLeft]-p[.mouthRight])*0.075
        let round = p[.mouthPucker]*0.059 + p[.mouthFunnel]*0.042
        func lips(_ u: Float) -> (Float, Float, Float) {
            let left = u > 0
            let stretch = p[left ? .mouthStretchLeft : .mouthStretchRight]
            let smile = p[left ? .mouthSmileLeft : .mouthSmileRight]
            let frown = p[left ? .mouthFrownLeft : .mouthFrownRight]
            let dimple = p[left ? .mouthDimpleLeft : .mouthDimpleRight]
            let press = p[left ? .mouthPressLeft : .mouthPressRight]
            let x = centerX + u * (width + stretch * 0.078 + dimple * 0.037 + smile * 0.046)
            let y: Float = -0.355 + u*u * (smile-frown+0.35*dimple)*0.103
            let bell = sqrt(max(0,1-u*u))
            let top = y + bell * (0.008 + 0.04 * (p[.mouthShrugUpper]+upper) + jaw*0.038)
            let gap = 0.007 + (jaw * 0.18 + 0.019 * (lower+upper)) * (1-p[.mouthClose])
            let bottom = min(top-0.003, top-bell*gap*(1-press*0.42)+p[.mouthShrugLower]*0.01)
            return (x,bottom,top)
        }
        strip({ u in
            let (x,b,t) = lips(u)
            return (vertex(x,b,0.035+round),vertex(x,t,0.035+round))
        }, ink)
        strip({ u in
            let (x,b,t) = lips(u * 0.76)
            let a = b + (t-b)*(0.15+0.5*p[.tongueOut])
            return (vertex(x,b,0.045+round),vertex(x,a,0.045+round))
        }, Point(0.83,0.30,0.32))
        strip({ u in
            let (x,b,t) = lips(u * 0.85)
            return (vertex(x,t-(t-b)*0.18,0.047+round),vertex(x,t,0.047+round))
        }, white)
        for top in [false,true] {
            strip({ u in
                let (x,b,t) = lips(u)
                let roll = p[top ? .mouthRollUpper : .mouthRollLower]
                let thickness = (1-u*u) * (top ? 0.035 : 0.048) * (1 - roll*0.6)
                return (vertex(x,top ? t : b-thickness,0.055+round),
                        vertex(x,top ? t+thickness : b,0.055+round))
            }, lip)
        }
    }
}

/// The editor describes speech on quarter-second ticks, but the active
/// viseme in preview metrics follows the exact playhead. Index a validated
/// lane once, retaining source order even for tiny permissible overlaps.
struct VisemeTimeline: Sendable {
    private struct Window: Sendable {
        var first: Int?
        var end = 0
        var speakingAtStart = false
    }
    private let segments: [Segment]
    private let windows: [Window]

    init(_ speech: Speech) {
        segments = speech.visemes
        // Speech.validate allows a segment to extend 100 µs past duration.
        var windows = [Window](repeating: Window(), count: Int(speech.duration * 4) + 2)
        for (i, segment) in speech.visemes.enumerated() where segment.start < segment.end {
            let end = Int((segment.end * 4).rounded(.up))
            for tick in Int(segment.start * 4)..<end {
                if windows[tick].first == nil { windows[tick].first = i }
                windows[tick].end = i + 1
                if segment.viseme != "sil", segment.start <= Double(tick) / 4 {
                    windows[tick].speakingAtStart = true
                }
            }
        }
        self.windows = windows
    }

    private func window(at seconds: Double) -> Window? {
        let tick = seconds * 4
        guard tick >= 0, tick < Double(windows.count) else { return nil }
        return windows[Int(tick)]
    }

    func speakingAtTick(_ seconds: Double) -> Bool {
        window(at: seconds)?.speakingAtStart ?? false
    }

    func active(at seconds: Double) -> String {
        guard let window = window(at: seconds), let first = window.first else { return "sil" }
        return segments[first..<window.end].first { $0.start <= seconds && seconds < $0.end }?.viseme ?? "sil"
    }
}

extension Engine {
    static func orientation(_ pose: Pose) -> simd_quatf {
        let angles = pose.values
        let x = simd_quatf(angle: angles[52], axis: [1,0,0])
        let y = simd_quatf(angle: angles[53], axis: [0,1,0])
        let z = simd_quatf(angle: angles[54], axis: [0,0,1])
        return z * y * x
    }

    public static func preview(_ project: Project, mode: Int, time: Double) throws -> Preview {
        try Session(project).preview(mode: mode, time: time)
    }

    public struct Session: Sendable {
        public let project: Project
        private let driver: Performer
        private let visemes: VisemeTimeline
        public let curves: [[Float]]
        public let phonemes: [PhoneMarker]
        public let waveform: [SIMD2<Float>]
        public var duration: Double { driver.speech.duration }
        public var frameClock: FaceFrameClock { FaceFrameClock(durationMicroseconds:driver.microseconds) }
        public var emotionArc: [EmotionSegment] { driver.emotionArc ?? [] }
        public func attendedTarget(at progress: Double) -> UInt32? {
            guard (0...1).contains(progress) else { return nil }
            return driver.gazeReplay.attendedID(at:frameClock.playhead(progress))
        }
        public func pose(at progress: Double) -> [Float] {
            let clock = frameClock
            return clock.sample(at:clock.playhead(progress)) { index in
                driver.pose(at:clock.seconds(at:index)).values
            }
        }
        func rigPose(_ calibration: S11Contact,at progress: Double,fit: S11Fit) -> [Float] {
            let clock = frameClock
            return clock.sample(at:clock.playhead(progress)) { index in
                calibration.fit(driver.pose(at:clock.seconds(at:index)).values,using:fit)
            }
        }
        public func description(at progress: Double) -> String {
            let seconds = floor(frameClock.playhead(progress)*4)/4
            let sample = driver.pose(at: seconds)
            let speaking = visemes.speakingAtTick(seconds)
            let gaze = sample.values[55]
            let eyes = sample[.eyeBlinkLeft] > 0.7 ? "eyes closed" : gaze > 0.12 ? "eyes left" : gaze < -0.12 ? "eyes right" : "eyes forward"
            return "\(speaking ? "Speaking" : "Paused"), \(Engine.emotions[driver.emotion]), \(eyes)"
        }

        public init(_ project: Project) throws {
            self.project = project
            let driver = try Performer(project)
            self.driver = driver
            visemes = VisemeTimeline(driver.speech)
            phonemes = driver.speech.phonemeTrack.map { PhoneMarker(symbol: $0.phoneme, stress: $0.stress, start: $0.start, end: $0.end) }
            let features = driver.speech.prosody ?? []
            let step = max(1,(features.count + 1199)/1200)
            waveform = stride(from: 0, to: features.count, by: step).map { i in
                let slice = features[i..<min(i+step,features.count)]
                let low = slice.map { $0.low ?? -$0.energy }.min() ?? 0
                let high = slice.map { $0.high ?? $0.energy }.max() ?? 0
                return SIMD2(low, high)
            }
            var curves = [[Float]](repeating: [], count: 3)
            let count = min(driver.count, 360)
            let clock = FaceFrameClock(durationMicroseconds:driver.microseconds)
            // The graph is evenly spaced in screen time, even when the final
            // interval is short. Reuse a shared key between adjacent samples.
            var cachedIndex = -1
            var cached = [Float]()
            for i in 0..<count {
                let seconds = clock.playhead(Double(i) / Double(count-1))
                let values = clock.sample(at:seconds) { index in
                    if cachedIndex != index {
                        cached = driver.pose(at:clock.seconds(at:index)).values
                        cachedIndex = index
                    }
                    return cached
                }
                let sample = Pose(values:values)
                curves[0].append(sample[.jawOpen])
                curves[1].append(sample[.mouthFunnel])
                curves[2].append(sample[.eyeBlinkLeft])
            }
            self.curves = curves
        }

        public func preview(mode: Int, time: Double) -> Preview {
            let seconds = frameClock.playhead(time)
            var pose = Pose(values:self.pose(at:time))
            let active = visemes.active(at: seconds)
            var mesh = Mesh()
            if mode == 2 {
                for i in 0..<52 {
                    let x = Float(i % 13) * 0.20 - 1.2
                    let y = Float(3 - i / 13) * 0.46 - 0.86
                    let h = pose.values[i] * 0.39 + 0.025
                    let color = i < 22 ? Point(0.28,0.75,0.84) : Point(0.98,0.33,0.44)
                    mesh.box([x, y+h/2, 0], size: [0.15,h,0.13], color: color)
                }
            } else {
                if mode == 1 {
                    for i in 0..<22 { pose.values[i] = 0 }
                    for i in 52..<55 { pose.values[i] = 0 }
                }
                let mask = Mask(pose)
                let rotation = orientation(pose)
                for i in stride(from: 0, to: mask.points.count, by: 3) {
                    mesh.triangle(rotation.act(mask.points[i]), rotation.act(mask.points[i+1]),
                                  rotation.act(mask.points[i+2]), mask.colors[i])
                }
            }
            let metrics = [("Emotion", emotions[driver.emotion].capitalized), ("Viseme", active),
                           ("Time", String(format: "%.2f s", seconds)), ("Blinks", "\(driver.blinks.count)"),
                           ("Frames", "\(driver.count)")]
            return Preview(mesh: mesh, metrics: metrics, curves: curves, labels: ["Jaw", "Funnel", "Blink"], duration: driver.speech.duration)
        }
    }
}

import SwiftUI
import StudioKit

/// Keep the line drawing independent of the dark viewport and the app accent.
/// Both the editor and the capture viewer use this same opaque drawing surface.
struct FaceSchematic: View {
    let values: [Float]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let scale = max(0.01, min(size.width / 315, size.height / 340))
            let yaw = CGFloat(values[53])
            let pitch = CGFloat(values[52])
            context.translateBy(x: size.width / 2 + yaw * 50 * scale, y: size.height / 2 + pitch * 40 * scale)
            context.rotate(by: .radians(Double(values[54])))
            context.scaleBy(x: scale, y: scale)
            let stroke: CGFloat = contrast == .increased ? 3.6 : 2.7
            let ink = Color.black
            func v(_ key: String) -> CGFloat {
                guard let i = FaceStyle.channels.firstIndex(of: key) else { return 0 }
                return CGFloat(values[i])
            }
            func trace(_ path: Path, _ width: CGFloat) {
                context.stroke(path, with: .color(ink),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            let jaw = v("jawOpen") * (1 - v("mouthClose"))
            let chin = 130 + jaw * 14
            var outline = Path()
            outline.move(to: CGPoint([0,-136]))
            outline.addCurve(to: CGPoint([113,-36]), control1: CGPoint([84,-136]), control2: CGPoint([113,-101]))
            outline.addCurve(to: CGPoint([0,chin]), control1: CGPoint([113,53]), control2: CGPoint([64,chin]))
            outline.addCurve(to: CGPoint([-113,-36]), control1: CGPoint([-64,chin]), control2: CGPoint([-113,53]))
            outline.addCurve(to: CGPoint([0,-136]), control1: CGPoint([-113,-101]), control2: CGPoint([-84,-136]))
            outline.closeSubpath()
            trace(outline, stroke)

            for sign: CGFloat in [-1, 1] {
                let side = sign < 0 ? "Right" : "Left"
                let x = 44 * sign + yaw * 50
                let brow = -52 - v("browInnerUp") * 11 + v("browDown" + side) * 9
                let outer = -53 - v("browOuterUp" + side) * 13
                var line = Path()
                line.move(to: CGPoint([x - sign * 23,brow]))
                line.addQuadCurve(to: CGPoint([x + sign * 25,outer]), control: CGPoint([x,-67 - v("browInnerUp") * 5]))
                trace(line, stroke * 1.35)

                let open = (1 - v("eyeBlink" + side)) * (1 - v("eyeSquint" + side) * 0.55)
                let height = open * (19 + v("eyeWide" + side) * 9)
                let y = -20 - v("cheekSquint" + side) * 4
                var lid = Path()
                lid.move(to: CGPoint([x - 22,y]))
                lid.addQuadCurve(to: CGPoint([x + 22,y]), control: CGPoint([x,y - height * 1.15]))
                lid.addQuadCurve(to: CGPoint([x - 22,y]), control: CGPoint([x,y + height * 0.85]))
                lid.closeSubpath()
                var eye = context
                eye.clip(to: lid)
                let i = sign < 0 ? 58 : 55
                let dx = min(15, max(-15, CGFloat(values[i]) * 34))
                let dy = min(7, max(-7, CGFloat(values[i + 1]) * 22))
                let pupil = CGRect(x: x + dx - 6.5, y: y - 8 - dy, width: 13, height: 13)
                eye.fill(Path(ellipseIn: pupil), with: .color(ink))
                trace(lid, stroke * 0.84)
            }
            var nose = Path()
            let n = yaw * 86
            nose.move(to: CGPoint([n,-12]))
            nose.addLine(to: CGPoint([n-6,16]))
            nose.addLine(to: CGPoint([n+4,19]))
            trace(nose, stroke * 0.8)

            let width = 38 - 15 * v("mouthPucker") - 10 * v("mouthFunnel")
            let center = n * 0.6 + (v("mouthLeft") - v("mouthRight")) * 15
            let y: CGFloat = 57
            func corner(_ side: String, _ sign: CGFloat) -> CGPoint {
                CGPoint(x: center + sign * (width + 12 * v("mouthStretch" + side)),
                        y: y - 14 * v("mouthSmile" + side) + 13 * v("mouthFrown" + side))
            }
            let left = corner("Right", -1), right = corner("Left", 1)
            var mouth = Path()
            mouth.move(to: left)
            mouth.addQuadCurve(to: right, control: CGPoint([center,y - jaw * 22]))
            mouth.addQuadCurve(to: left, control: CGPoint([center,y + jaw * 56]))
            trace(mouth, stroke)
        }
        .background(Color.white)
        .clipped()
    }
}

private extension CGPoint {
    init(_ components: [CGFloat]) { self.init(x:components[0],y:components[1]) }
}

struct ChannelMeters: View {
    let values: [Float]
    @Binding var all: Bool
    private let listed = ["jawOpen","mouthFunnel","mouthPucker","mouthClose","mouthSmileLeft","browInnerUp","eyeBlinkLeft","cheekSquintLeft"]
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("Channels (of 52)").font(.caption.bold())
                Spacer()
                Button("All",systemImage:"list.bullet") { all = true }
                    .controlSize(.small).accessibilityLabel("Show all 52 channels")
            }
            ForEach(listed,id:\.self) { name in
                ChannelMeter(name:name,values:values)
            }
            Text("+ head rotation, two eye directions").font(.caption2).foregroundStyle(Theme.hudSecondary)
        }.foregroundStyle(Theme.hudText)
            .padding(12).background(Theme.viewportPanel,in:RoundedRectangle(cornerRadius:10))
            .environment(\.colorScheme,.dark)
    }
}

struct ChannelMeter: View {
    let name: String
    let values: [Float]
    var body: some View {
        let value = Double(values[FaceStyle.channels.firstIndex(of:name) ?? 0])
        return VStack(spacing:2) {
            HStack {
                Text(name)
                Spacer()
                Text(value,format:.number.precision(.fractionLength(2))).monospacedDigit()
            }.font(.caption)
            GeometryReader { g in
                Capsule().fill(.secondary.opacity(0.25))
                Capsule().fill(Theme.accent).frame(width:g.size.width*value)
            }.frame(height:4)
        }.accessibilityElement(children:.ignore).accessibilityLabel(name)
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}

extension View {
    /// Leave mouse scrubbing continuous. Arrow keys and VoiceOver visit the
    /// same exported poses, including keys that share a rounded time label.
    @ViewBuilder
    func faceFrameNavigation(_ clock: FaceFrameClock?, progress: Binding<Double>) -> some View {
        if let clock {
            let seconds = progress.wrappedValue * clock.duration
            let frame = String(localized: "Frame \(clock.nearestFrame(to:seconds))")
            let elapsed = String(format:String(localized: "%.3f of %.3f seconds"),seconds,clock.duration)
            self
                .onKeyPress(.leftArrow) {
                    progress.wrappedValue = clock.step(from:progress.wrappedValue,forward:false)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    progress.wrappedValue = clock.step(from:progress.wrappedValue,forward:true)
                    return .handled
                }
                .accessibilityValue(Text(verbatim:"\(frame) · \(elapsed)"))
                .accessibilityAdjustableAction { direction in
                    progress.wrappedValue = clock.step(from:progress.wrappedValue,forward:direction == .increment)
                }
        } else {
            self.disabled(true)
        }
    }
}

struct PerformanceTimeline: View {
    let session: Engine.Session
    let title: String
    @Binding var time: Double
    let chooseSpeech: () -> Void
    var reference: ReferenceLane?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            if let events = session.project.gazeTargets, !events.isEmpty {
                HStack(spacing:8) {
                    Group {
                        if let id = session.attendedTarget(at: time) {
                            ViewThatFits(in: .horizontal) {
                                Text("Target #\(id)")
                                Text(verbatim: "#\(id)")
                            }.accessibilityLabel("Attending target \(id)")
                        } else {
                            Text("Idle")
                        }
                    }
                    .font(.caption.weight(.medium)).monospacedDigit().frame(width:77,alignment:.leading)
                    .help("Target selected by the gaze controller at this frame")
                    Canvas { context, size in
                        for i in events.indices where events[i].time < session.duration {
                            let first = events[i]
                            let start = size.width * first.time / session.duration
                            let end = i+1 < events.count ? min(session.duration, events[i+1].time) : session.duration
                            let width = size.width * end / session.duration - start
                            guard width > 0, !first.targets.isEmpty else { continue }
                            let box = CGRect(x:start,y:1,width:max(1,width-1),height:18)
                            context.fill(Path(roundedRect:box,cornerRadius:4),with:.color(Theme.accent.opacity(0.22)))
                            let label = first.targets.map { "#\($0.id)" }.joined(separator:" ")
                            if width > CGFloat(label.count * 7 + 10) {
                                context.draw(Text(label).font(.caption2),at:CGPoint(x:box.midX,y:10))
                            }
                        }
                        context.fill(Path(CGRect(x:size.width*time,y:0,width:1.5,height:20)),with:.color(.primary))
                    }
                    .contentShape(Rectangle())
                    .overlay {
                        GeometryReader { g in
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {
                                time = min(1,max(0,$0.location.x/max(1,g.size.width)))
                            })
                        }
                    }
                    .accessibilityLabel("Moving targets")
                    .accessibilityValue("\(events.count)")
                    .accessibilityAdjustableAction { direction in
                        let t = time*session.duration
                        let next = direction == .increment ? events.first { $0.time > t+0.001 }?.time ?? session.duration
                            : events.last { $0.time < t-0.001 }?.time ?? 0
                        time = min(1,next/session.duration)
                    }
                }.frame(height:20)
            }
            HStack(spacing:8) {
                VStack(alignment:.leading,spacing:5) {
                    Text("Phonemes").frame(height:25)
                    Text("Audio").frame(height:30)
                    Text("Curves").frame(height:52)
                }.font(.caption.weight(.medium)).frame(width:77,alignment:.leading)
                GeometryReader { g in
                    timeline(size:g.size)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0).onChanged { v in
                            if g.size.width > 0 { time = max(0,min(1,v.location.x/g.size.width)) }
                        })
                        .overlay(alignment:.topLeading) {
                            if session.waveform.isEmpty {
                                Button("Choose the audio file…", action: chooseSpeech).controlSize(.small).offset(y:33)
                            }
                        }
                        .focusable()
                        .accessibilityLabel("Speech timeline")
                        .faceFrameNavigation(session.frameClock,progress:$time)
                }
            }.frame(height:117)
            if let reference { ReferenceRow(reference: reference, duration: session.duration, time: time).id(reference.id) }
            HStack(spacing:12) {
                Text(title).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Spacer()
                ForEach(["jawOpen","mouthFunnel","eyeBlinkLeft"],id:\.self) { name in
                    HStack(spacing:4) {
                        Circle().fill(name == "jawOpen" ? Theme.accent : name == "mouthFunnel" ? Color.teal : Color.orange).frame(width:7,height:7)
                        Text(name)
                    }
                }
            }.font(.caption)
        }
    }

    private func timeline(size: CGSize) -> some View {
        Canvas { context, bounds in
            let w = bounds.width
            let line: CGFloat = contrast == .increased ? 2.4 : 1.5
            for event in session.project.reactionCues ?? [] where event.time <= session.duration {
                let x = CGFloat(event.time/session.duration)*w
                let marker = CGRect(x:x,y:66,width:2,height:5+CGFloat(event.intensity)*38)
                context.fill(Path(marker),with:.color(Theme.accent.opacity(0.65)))
            }
            for y: CGFloat in [28,63,116] {
                context.fill(Path(CGRect(x:0,y:y,width:w,height:1)),with:.color(Theme.separator))
            }
            for phone in session.phonemes where phone.symbol != "sil" && phone.symbol != "sp" {
                let x = CGFloat(phone.start/session.duration)*w
                let dx = CGFloat((phone.end-phone.start)/session.duration)*w
                guard dx > 1 else { continue }
                let box = Path(roundedRect:CGRect(x:x+1,y:1,width:max(1,dx-2),height:23),cornerRadius:4)
                context.fill(box,with:.color(Theme.accent.opacity(phone.stressed ? 0.15 : 0.06)))
                context.stroke(box,with:.color(phone.stressed ? Theme.accent : Theme.separator),lineWidth:phone.stressed ? line : 0.6)
                if dx > 20 { context.draw(Text(phone.label).font(.caption2.monospaced()),at:CGPoint(x:x+dx/2,y:13)) }
            }
            if !session.waveform.isEmpty {
                let peak = max(0.001,session.waveform.map { max(abs($0.x),abs($0.y)) }.max() ?? 0)
                var wave = Path()
                for (i, sample) in session.waveform.enumerated() {
                    let x = (CGFloat(i)+0.5)*w/CGFloat(session.waveform.count)
                    wave.move(to:CGPoint(x:x,y:46-CGFloat(sample.y/peak)*13))
                    wave.addLine(to:CGPoint(x:x,y:46-CGFloat(sample.x/peak)*13))
                }
                context.stroke(wave,with:.color(.secondary),lineWidth:max(1,w/CGFloat(session.waveform.count)))
            }
            for (index, curve) in session.curves.enumerated() {
                var path = Path()
                for (i,v) in curve.enumerated() {
                    let p = CGPoint(x:CGFloat(i)*w/CGFloat(curve.count-1),y:113-CGFloat(v)*46)
                    if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
                }
                let color: Color = [Theme.accent,.teal,.orange][index]
                context.stroke(path,with:.color(color),lineWidth:line)
            }
            context.fill(Path(CGRect(x:w*time,y:0,width:1.5,height:116)),with:.color(.primary))
        }
    }
}

/// A captured take of the same line, shown under the bake's curves on the same time axis.
struct ReferenceLane {
    let id = UUID()
    let capture: ImportedCapture
    let name: String
    var comparison: CaptureComparison?
    var failure: String?
}

private struct ReferenceRow: View {
    let reference: ReferenceLane
    let duration: Double
    let time: Double
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var curves = [[Float]]()

    var body: some View {
        HStack(spacing:8) {
            Text("Reference").font(.caption.weight(.medium)).frame(width:77,alignment:.leading)
            Canvas { context, size in
                guard duration > 0 else { return }
                let capture = reference.capture
                // The capture keeps its own length: one second is as wide here as in the lanes above.
                let end = min(1, capture.duration / duration) * size.width
                for (curve,color) in zip(curves,[Theme.accent,Color.teal,Color.orange]) {
                    guard curve.count > 1 else { continue }
                    var path = Path()
                    for (i, v) in curve.enumerated() {
                        let p = CGPoint(x: CGFloat(i) * end / CGFloat(curve.count - 1), y: size.height - 2 - CGFloat(v) * (size.height - 4))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.2, dash: [4, 2]))
                }
                context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(Theme.separator))
                context.fill(Path(CGRect(x: size.width * time, y: 0, width: 1.5, height: size.height)), with: .color(.primary))
            }
            .accessibilityLabel("Reference capture curves")
            .accessibilityValue(summary)
            .task(id:duration) {
                curves = ["jawOpen","mouthFunnel","eyeBlinkLeft"].map {
                    reference.capture.curve($0,points:240,through:duration)
                }
            }
        }.frame(height:40)
        HStack(spacing:8) {
            Text(reference.name).lineLimit(1).truncationMode(.middle).frame(width:77,alignment:.leading)
            Text(summary).lineLimit(2).monospacedDigit().help(summary)
            Spacer()
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var summary: String {
        if let failure = reference.failure { return failure }
        guard let result = reference.comparison else { return String(localized: "Comparing…") }
        return String(format: String(localized: "Offset %+.0f ms · jaw and mouth %.3f · brows %.3f · eyes %.3f · head %.3f rad · gaze %.1f°"),
                      result.offset * 1000, result.jawMouth, result.brows, result.eyesLids, result.head, result.gazeDegrees)
    }
}

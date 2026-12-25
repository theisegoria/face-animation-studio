import SwiftUI
import ARKit
import CompanionFormat
import FaceCaptureCore

struct CaptureView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                preview
                prompter
                meters
                controls
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .navigationTitle("Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { QualityBadge(snapshot: model.snapshot, replay: model.mode == .replay) }
            }
        }
        .onAppear { model.startEngine() }
        .onDisappear { model.leaveCapture() }
    }

    private var found: Bool { model.snapshot.quality != .noFace }

    @ViewBuilder private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20).fill(Color.black)
            switch model.mode {
            case .live:
                if let source = model.liveSource { CameraPreview(session: source.session).clipShape(RoundedRectangle(cornerRadius: 20)) }
            case .replay:
                SchematicFace(bars: model.snapshot.bars)
            case .unavailable(let reason):
                VStack(spacing: 12) {
                    Image(systemName: "face.dashed").font(.largeTitle)
                    Text(reason).multilineTextAlignment(.center).font(.callout)
                    Button("Use the synthetic recording") { model.useReplay() }
                        .buttonStyle(.bordered).accessibilityIdentifier("useReplay")
                }.foregroundStyle(.white).padding()
            }
            if model.engine != nil {
                // The ring closes around the face when ARKit has found one.
                Ellipse().stroke(found ? Color.green : Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 4, dash: found ? [] : [10, 8]))
                    .padding(.horizontal, 70).padding(.vertical, 36)
                    .accessibilityLabel(found ? "Face found" : "No face found")
                    .accessibilityIdentifier("faceRing")
            }
            VStack {
                Spacer()
                Text(phaseText).font(.headline).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .accessibilityIdentifier("phaseLabel")
                    .padding(.bottom, 10)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var phaseText: String {
        if model.waitingForUnlock { return "Unlock to save this take" }
        if model.sealing { return "Saving…" }
        switch model.snapshot.phase {
        case .idle:
            if let failure = model.snapshot.failure { return failure }
            if model.engine == nil { return "Camera off" }
            return found ? "Ready. Hold the phone 30 to 60 cm away" : "Bring your face into the ring"
        case .neutral(let remaining):
            return "\(AppModel.neutralPrompt) · \(String(format: "%.1f", max(0, remaining)))"
        case .reading: return "Read the line"
        }
    }

    private var prompter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Line \(model.currentLineNumber) of \(model.currentLineCount)").font(.caption).foregroundStyle(.secondary)
                if let line = model.currentLine {
                    Text(line.language.uppercased()).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.2), in: Capsule())
                    if let emotion = line.emotion { Text(emotion).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Previous line", systemImage: "chevron.left") { model.step(-1) }
                    .labelStyle(.iconOnly).disabled(!model.canEditScript || model.currentLineNumber <= 1)
                Button("Next line", systemImage: "chevron.right") { model.step(1) }
                    .labelStyle(.iconOnly).disabled(!model.canEditScript || model.currentLineNumber >= model.currentLineCount)
                    .accessibilityIdentifier("nextLine")
            }
            Text(model.currentLine?.text ?? "Add a line in Script")
                .font(.title2.weight(.semibold)).lineLimit(3).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("prompterLine")
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var meters: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: model.snapshot.hasAudio ? "mic.fill" : "mic.slash").foregroundStyle(.secondary)
                ProgressView(value: Double(model.snapshot.level)).tint(model.snapshot.level > 0.95 ? .red : .green)
                    .accessibilityLabel("Audio level").accessibilityIdentifier("levelMeter")
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                ForEach(model.snapshot.bars, id: \.name) { bar in
                    GridRow {
                        Text(bar.name).font(.caption2.monospaced()).lineLimit(1)
                        ProgressView(value: Double(bar.value)).accessibilityLabel(bar.name)
                    }
                }
            }
            .frame(minHeight: 110, alignment: .top)
            .accessibilityIdentifier("coefficientBars")
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack {
                Button("Retake", systemImage: "arrow.counterclockwise") { model.retake() }
                    .buttonStyle(.bordered)
                    .disabled(!model.canRetake)
                    .accessibilityHint("Keeps the previous recording until this take is saved.")
                    .accessibilityIdentifier("retakeButton")
                Spacer()
                if model.snapshot.failure != nil && !model.sealing && !model.isRecording {
                    Button("Restart", systemImage: "arrow.clockwise") { model.restartAfterFailure() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityHint("Restarts the camera without starting a new take.")
                        .accessibilityIdentifier("restartCamera")
                } else {
                    Button {
                        if model.isRecording { model.stopTake() } else { model.record() }
                    } label: {
                        Label(model.isRecording ? "Stop" : "Record", systemImage: model.isRecording ? "stop.fill" : "record.circle")
                            .font(.title3.bold()).frame(minWidth: 130)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(model.waitingForUnlock || model.sealing || (!model.isRecording && !model.canRecord))
                    .accessibilityIdentifier("recordButton")
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text(String(format: "%.1f s", model.snapshot.elapsed)).monospacedDigit()
                        .accessibilityIdentifier("elapsed")
                    Text("\(model.snapshot.frames) frames").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .accessibilityIdentifier("frameCount")
                }.frame(minWidth: 84, alignment: .trailing)
            }
            if let message = model.message {
                Text(message).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("captureMessage")
            } else if let take = model.reviewedTake {
                Text("Saved take \(take.take ?? 1): \(String(format: "%.1f", take.durationSeconds)) s, \(take.frameCount) frames, \(take.droppedFrames) dropped")
                    .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("takeSaved")
            } else {
                Text(String(format: "%.0f frames per second", model.snapshot.framesPerSecond))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

struct QualityBadge: View {
    let snapshot: CaptureEngine.Snapshot
    let replay: Bool

    var body: some View {
        let (text, color): (String, Color) = switch snapshot.quality {
        case .good: (replay ? "Replay" : "Tracking good", .green)
        case .limited: ("Tracking limited", .orange)
        case .noFace: ("No face", .secondary)
        }
        Label(text, systemImage: "circle.fill").font(.caption).foregroundStyle(color)
            .accessibilityIdentifier("qualityBadge")
    }
}

/// The front camera as ARKit sees it. ARKit shows the selfie view mirrored.
struct CameraPreview: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        view.automaticallyUpdatesLighting = false
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {
        if view.session !== session { view.session = session }
    }
}

/// A line drawing driven by the live coefficients, shown when there is no camera picture.
struct SchematicFace: View {
    let bars: [CaptureEngine.Bar]

    var body: some View {
        Canvas { context, size in
            func value(_ name: String) -> CGFloat { CGFloat(bars.first { $0.name == name }?.value ?? 0) }
            let w = min(size.width, size.height) * 0.5, centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let stroke = GraphicsContext.Shading.color(.white)
            context.stroke(Path(ellipseIn: CGRect(x: centre.x - w * 0.42, y: centre.y - w * 0.56, width: w * 0.84, height: w * 1.12)),
                           with: stroke, lineWidth: 2)
            for side in [-1.0, 1.0] {
                let open = 1 - value(side < 0 ? "eyeBlinkLeft" : "eyeBlinkRight")
                context.stroke(Path(ellipseIn: CGRect(x: centre.x + side * w * 0.17 - w * 0.07, y: centre.y - w * 0.14 - w * 0.035 * open,
                                                      width: w * 0.14, height: max(1, w * 0.07 * open))), with: stroke, lineWidth: 2)
            }
            let jaw = value("jawOpen")
            context.stroke(Path(ellipseIn: CGRect(x: centre.x - w * 0.13, y: centre.y + w * 0.2, width: w * 0.26,
                                                  height: max(2, w * 0.22 * jaw))), with: stroke, lineWidth: 2)
        }
        .accessibilityLabel("Schematic face")
    }
}

import AVFAudio
import FaceCaptureCore
import SwiftUI

/// A read-only inspection of a saved take, with the same clock as the Mac importer.
struct TakeReviewView: View {
    let library: TakeLibrary
    let take: TakeSummary
    @Environment(\.dismiss) private var dismiss
    @State private var review: TakeReview?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let review {
                    ReviewPlayer(take: take, review: review)
                } else if let error {
                    ContentUnavailableView("Couldn’t open take", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else {
                    ProgressView("Checking recording…")
                }
            }
            .navigationTitle("Take \(take.take ?? 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("reviewDone")
                }
            }
        }
        .task(id: take.id) {
            let job = Task.detached(priority: .userInitiated) { [library, take] in try library.review(take) }
            do {
                let item = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                if !Task.isCancelled { review = item }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct ReviewPlayer: View {
    let take: TakeSummary
    let review: TakeReview
    @Environment(\.scenePhase) private var phase
    @State private var position = 0.0
    @State private var playing = false
    @State private var muted = false
    @State private var audio: AVAudioPlayer?
    @State private var audioFailed = false

    private var index: Int { review.frameIndex(at: position) }
    private var sample: TakeReview.Sample { review.samples[index] }

    var body: some View {
        let activeGap = review.gap(at: position)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(take.prompt.text).font(.title2.bold()).textSelection(.enabled)
                    if !review.words.isEmpty {
                        Label(review.word(at: position) ?? "—", systemImage: "text.word.spacing")
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(spacing: 14) {
                    HStack {
                        if activeGap != nil {
                            Label("Tracking gap", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline).foregroundStyle(.orange)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("reviewActiveGap")
                        } else {
                            Text(position < review.neutralEnd ? "Neutral" : "Reading").font(.headline)
                        }
                        Spacer()
                        Text("Frame \(index + 1) of \(review.samples.count)")
                            .foregroundStyle(.secondary).font(.subheadline).monospacedDigit()
                            .accessibilityIdentifier("reviewFrame")
                    }
                    SignalPlot(review: review)
                        .overlay {
                            GeometryReader { bounds in
                                Capsule().fill(.primary).frame(width: 2)
                                    .offset(x: (bounds.size.width - 2) * fraction)
                            }
                        }
                        .frame(height: 156)
                        .accessibilityHidden(true)
                    HStack {
                        signal("Jaw", sample.jaw, .pink)
                        Spacer()
                        signal("Funnel", sample.funnel, .teal)
                        Spacer()
                        signal("Blink", sample.blink, .indigo)
                    }
                }
                .padding()
                .background(.background, in: .rect(cornerRadius: 18))
                transport
                VStack(alignment: .leading, spacing: 10) {
                    Text("Tracking").font(.headline)
                    LabeledContent("Reliable frames", value: "\(review.reliableCount) / \(review.samples.count)")
                        .accessibilityIdentifier("reviewTracking")
                    LabeledContent("Dropped frames", value: "\(take.droppedFrames)")
                    if !review.trackingGaps.isEmpty {
                        LabeledContent("Gaps over 100 ms", value: "\(review.trackingGaps.count)")
                            .accessibilityIdentifier("reviewGapCount")
                        Button("Next gap", systemImage: "forward.end") {
                            if let gap = review.nextGap(after: position) {
                                pause()
                                position = gap.midpoint
                            }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Pauses at the middle of the next tracking gap.")
                        .accessibilityIdentifier("reviewNextGap")
                        if let activeGap {
                            Text(String(format: "%.3f–%.3f s", activeGap.start, activeGap.end))
                                .font(.subheadline)
                                .accessibilityIdentifier("reviewGapRange")
                        }
                    }
                    if !sample.reliable {
                        Label(sample.tracked ? "Limited camera tracking" : "Face tracking lost",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    if !review.unreliableStarts.isEmpty {
                        Button("Next tracking issue", systemImage: "forward.end") {
                            let starts = review.unreliableStarts
                            if let next = starts.first(where: { $0 > index }) ?? starts.first { seek(next) }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("reviewNextIssue")
                    }
                }
                .monospacedDigit()
                .padding()
                .background(.background, in: .rect(cornerRadius: 18))
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onAppear {
            guard let data = review.audio else { return }
            audio = try? AVAudioPlayer(data: data)
            audioFailed = audio == nil
        }
        .onDisappear { pause(); audio = nil }
        .onChange(of: phase) { _, next in if next != .active { pause() } }
        .task(id: playing) {
            guard playing else { return }
            let start = ProcessInfo.processInfo.systemUptime - position
            startSound()
            while playing && !Task.isCancelled {
                position = min(review.duration, ProcessInfo.processInfo.systemUptime - start)
                if position >= review.duration { pause(); break }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { break }
            }
        }
    }

    private var fraction: CGFloat {
        review.duration > 0 ? CGFloat(position / review.duration) : 0
    }

    private func signal(_ title: LocalizedStringKey, _ value: Float, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(title) } icon: {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(Double(value), format: .percent.precision(.fractionLength(0))).monospacedDigit().bold()
        }
        .accessibilityElement(children: .combine)
    }

    private var transport: some View {
        VStack(spacing: 10) {
            Slider(value: Binding(get: { position }, set: { pause(); position = $0 }),
                   in: 0...max(0.001, review.duration)) {
                Text("Review time")
            } onEditingChanged: { editing in if editing { pause() } }
                .disabled(review.duration == 0)
                .accessibilityIdentifier("reviewScrub")
            HStack {
                Text(String(format: "%.2f s", position))
                Spacer()
                Text(String(format: "%.2f s", review.duration))
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 24) {
                Button("Previous frame", systemImage: "backward.frame.fill") { seek(index - 1) }
                    .disabled(index == 0).accessibilityIdentifier("reviewPrevious")
                Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                    if playing { pause() }
                    else {
                        if position >= review.duration { position = 0 }
                        playing = true
                    }
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.circle).controlSize(.extraLarge)
                .disabled(review.duration == 0).accessibilityIdentifier("reviewPlay")
                Button("Next frame", systemImage: "forward.frame.fill") { seek(index + 1) }
                    .disabled(index + 1 == review.samples.count).accessibilityIdentifier("reviewNext")
            }
            .labelStyle(.iconOnly).font(.title2)
            HStack {
                if review.neutralEnd > 0 && review.neutralEnd < review.duration {
                    Button("Skip neutral", systemImage: "forward.end") {
                        pause()
                        position = review.neutralEnd
                    }
                    .accessibilityIdentifier("reviewReading")
                }
                Spacer()
                if audioFailed {
                    Text("Audio unavailable").foregroundStyle(.secondary)
                } else if audio != nil {
                    Button(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.slash" : "speaker.wave.2") {
                        muted.toggle()
                        audio?.volume = muted ? 0 : 1
                    }.accessibilityIdentifier("reviewMute")
                } else {
                    Text("No audio").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
        }
    }

    private func seek(_ frame: Int) {
        pause()
        guard review.samples.indices.contains(frame) else { return }
        position = review.samples[frame].time
    }

    private func pause() {
        playing = false
        audio?.stop()
    }

    private func startSound() {
        guard let audio, let time = review.audioPosition(at: position),
              time < audio.duration, time > position - review.duration else { return }
        audio.currentTime = max(0, time)
        audio.volume = muted ? 0 : 1
        let started = time < 0 ? audio.play(atTime: audio.deviceCurrentTime - time) : audio.play()
        audioFailed = !started
    }
}

/// Draw the bounded peak envelopes once. Only the playhead and the current
/// readings need the playback clock.
private struct SignalPlot: View {
    let review: TakeReview

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(review.envelope.count)
            let height = size.height / 3
            if review.duration > 0 {
                let neutral = size.width * CGFloat(review.neutralEnd / review.duration)
                context.fill(Path(CGRect(x: 0, y: 0, width: neutral, height: size.height)), with: .color(.secondary.opacity(0.10)))
                // Mark the actual clock interval even if no sample landed in it.
                var gaps = Path()
                for gap in review.trackingGaps {
                    let x = size.width * CGFloat(gap.start / review.duration)
                    let width = size.width * CGFloat((gap.end - gap.start) / review.duration)
                    gaps.addRect(CGRect(x: min(x, max(0, size.width - 2)), y: 0, width: max(2, width), height: 4))
                }
                context.fill(gaps, with: .color(.orange))
            }
            for (i, bin) in review.envelope.enumerated() where bin.warning {
                context.fill(Path(CGRect(x: CGFloat(i) * step, y: 0, width: max(2, step), height: size.height)),
                             with: .color(.orange.opacity(0.34)))
            }
            func trace(_ key: KeyPath<TakeReview.Bin, Float>, row: CGFloat, color: Color) {
                let floor = (row + 1) * height - 4
                var curve = Path()
                for (i, bin) in review.envelope.enumerated() {
                    let value = CGFloat(min(1, max(0, bin[keyPath: key])))
                    let point = CGPoint(x: (CGFloat(i) + 0.5) * step, y: floor - value * (height - 8))
                    if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                context.stroke(curve, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            trace(\.jaw, row: 0, color: .pink)
            trace(\.funnel, row: 1, color: .teal)
            trace(\.blink, row: 2, color: .indigo)
        }
    }
}

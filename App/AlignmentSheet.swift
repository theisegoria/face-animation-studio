import AppKit
import SwiftUI
import StudioKit
import UniformTypeIdentifiers

struct AlignmentSheet: View {
    let capture: ImportedCapture
    let project: Project
    let seek: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    private enum Scope { case whole, longest, frames, words }
    private struct Selection: Equatable {
        var scope = Scope.whole
        var firstFrame = 0, lastFrame: Int
        var firstWord = 0, lastWord: Int
    }
    private struct FileTarget {
        let id = UUID()
        let name: String
        let track: CaptureAlignment.ReferenceTrack
    }
    private struct Request: Equatable {
        let selection: Selection
        let targetID: UUID?
        let project: Project?
    }
    @State private var selection: Selection
    @State private var choosing = false
    @State private var reading: URL?
    @State private var saved: FileTarget?
    @State private var readIssue: String?
    @State private var report: CaptureAlignment.Report?
    @State private var problem: String?
    @State private var copying = false
    @State private var failedCopy = false

    init(capture: ImportedCapture, project: Project, seek: @escaping (Double) -> Void) {
        self.capture = capture
        self.project = project
        self.seek = seek
        _selection = State(initialValue:Selection(lastFrame:capture.frameCount-1,lastWord:max(0,capture.words.count-1)))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("Reference Alignment",systemImage:"waveform.path").font(.title2.bold())
                Spacer()
                Picker("Review range",selection:$selection.scope) {
                    Text("Whole take").tag(Scope.whole)
                    Text("Longest span").tag(Scope.longest)
                    Text("Frames").tag(Scope.frames)
                    if !capture.words.isEmpty { Text("Words").tag(Scope.words) }
                }.fixedSize()
            }
            HStack {
                Text("Compare capture with").foregroundStyle(.secondary)
                if let saved {
                    Text(verbatim:saved.name).lineLimit(1).truncationMode(.middle)
                } else { Text("Current project") }
                Spacer()
                if reading != nil { ProgressView().controlSize(.small) }
                if saved != nil { Button("Use Project") { saved = nil } }
                Button("Choose Track…",systemImage:"folder") { choosing = true }
            }.disabled(reading != nil)
            if selection.scope == .frames {
                bounds(first:$selection.firstFrame,last:$selection.lastFrame,maximum:capture.frameCount-1)
            } else if selection.scope == .words {
                bounds(first:$selection.firstWord,last:$selection.lastWord,maximum:capture.words.count-1)
            }
            if let report {
                AlignmentResults(report:report,capture:capture,canSeek:saved == nil) { seconds in
                    seek(min(1,max(0,seconds/report.bakeDuration)))
                    dismiss()
                }
            } else if let problem {
                ContentUnavailableView("Review unavailable",systemImage:"exclamationmark.triangle",
                                       description:Text(verbatim:problem))
            } else {
                ProgressView("Checking possible offsets…").frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack {
                Button("Copy Review JSON",systemImage:"doc.on.doc") { copying = true }
                    .disabled(report == nil || copying || reading != nil)
                    .help("Copies timing and residuals without word text or capture identifiers.")
                Spacer()
                Text("Review only. Neither track is shifted.").font(.callout).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width:800,height:615)
        .fileImporter(isPresented:$choosing,allowedContentTypes:[UTType(filenameExtension:"facetrack") ?? .data,.json]) { result in
            do { reading = try result.get() } catch { readIssue = error.localizedDescription }
        }
        .task(id:reading) {
            guard let url = reading else { return }
            defer { reading = nil }
            do {
                let track = try await Self.load(url)
                try Task.checkCancellation()
                saved = FileTarget(name:url.lastPathComponent,track:track)
            } catch is CancellationError { }
            catch { readIssue = error.localizedDescription }
        }
        .alert("Could not open the track",isPresented:Binding(get:{ readIssue != nil },set:{ if !$0 { readIssue = nil } })) {
            Button("OK") { readIssue = nil }
        } message: { Text(readIssue ?? "") }
        .task(id:Request(selection:selection,targetID:saved?.id,project:saved == nil ? project : nil)) {
            report = nil
            problem = nil
            do {
                try await Task.sleep(for:.milliseconds(140))
                let result = try await Self.review(capture,project,selection,saved?.track)
                try Task.checkCancellation()
                report = result
            } catch is CancellationError { }
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
        .task(id:copying) {
            guard copying else { return }
            defer { copying = false }
            guard let report else { return }
            do {
                let string = try await Self.json(report)
                try Task.checkCancellation()
                NSPasteboard.general.clearContents()
                failedCopy = !NSPasteboard.general.setString(string,forType:.string)
            } catch is CancellationError { }
            catch { failedCopy = true }
        }
        .alert("Could not copy the review.",isPresented:$failedCopy) { Button("OK") { } }
    }

    private func bounds(first: Binding<Int>, last: Binding<Int>, maximum: Int) -> some View {
        HStack {
            Text("First")
            TextField("First index",value:first,format:.number.grouping(.never)).labelsHidden().frame(width:74)
            Text("Last")
            TextField("Last index",value:last,format:.number.grouping(.never)).labelsHidden().frame(width:74)
            Text(verbatim:"0…\(maximum)").foregroundStyle(.secondary)
            Spacer()
            Button("Reset") { first.wrappedValue = 0; last.wrappedValue = maximum }
        }.monospacedDigit()
    }

    @concurrent private static func load(_ url: URL) async throws -> CaptureAlignment.ReferenceTrack {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try CaptureAlignment.ReferenceTrack(contentsOf:url)
    }

    @concurrent private static func review(_ take: ImportedCapture, _ project: Project, _ selection: Selection,
                                           _ saved: CaptureAlignment.ReferenceTrack?) async throws -> CaptureAlignment.Report {
        let frames: ClosedRange<Int>
        switch selection.scope {
        case .whole: frames = take.fullRange
        case .longest:
            guard let span = take.coverage.longest else {
                throw StudioError(String(localized:"No uninterrupted span is available."))
            }
            frames = span.frames
        case .frames:
            guard selection.firstFrame >= 0, selection.firstFrame < selection.lastFrame,
                  selection.lastFrame < take.frameCount else {
                throw StudioError(String(localized:"Choose at least two frames in order."))
            }
            frames = selection.firstFrame...selection.lastFrame
        case .words: frames = try take.wordRange(from:selection.firstWord,through:selection.lastWord)
        }
        if let saved { return try saved.review(take,frames:frames) }
        return try CaptureAlignment.review(take,with:project,frames:frames)
    }

    @concurrent private static func json(_ report: CaptureAlignment.Report) async throws -> String {
        try report.json()
    }
}

private struct AlignmentResults: View {
    let report: CaptureAlignment.Report
    let capture: ImportedCapture
    let canSeek: Bool
    let jump: (Double) -> Void
    @State private var words = false

    var body: some View {
        HStack(spacing:20) {
            LabeledContent("Usable frames") {
                Text(verbatim:"\(report.usableFrames) / \(report.selection.frameCount)")
            }
            LabeledContent("Interpolated") { Text(report.interpolatedFrames,format:.number) }
            LabeledContent("Held") { Text(report.selection.heldSamples,format:.number) }
            LabeledContent("Outside window") { Text(report.excludedEdges,format:.number) }
        }.fixedSize().font(.callout).monospacedDigit()
        if let offset = report.offsetMS {
            HStack(spacing:16) {
                Text(offset,format:.number.precision(.fractionLength(2)).sign(strategy:.always(includingZero:false)))
                    .font(.title2.bold())
                Text("ms")
                Text(offset > 0 ? "Bake is late" : offset < 0 ? "Bake is early" : "In step")
                Spacer()
                Text("Jaw and mouth RMS")
                number(report.originalRMS)
                Image(systemName:"arrow.right").accessibilityLabel("After alignment")
                number(report.alignedRMS)
            }.monospacedDigit()
        } else {
            Label(LocalizedStringKey(report.outcome.message),systemImage:"exclamationmark.triangle")
                .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
        }
        if !report.scores.isEmpty {
            AlignmentCurve(scores:report.scores,offset:report.offsetMS)
        }
        HStack {
            Text("Jaw and mouth residuals").font(.headline)
            Spacer()
            if !report.words.isEmpty {
                Picker("Breakdown",selection:$words) {
                    Text("Channels").tag(false)
                    Text("Words").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        if words && !report.words.isEmpty {
            Table(report.words) {
                TableColumn("Word") { word in
                    Text(verbatim:"\(word.index) · \(capture.words[word.index].word)").lineLimit(1)
                }
                TableColumn("Usable") { word in Text(verbatim:"\(word.used) / \(word.frames)") }
                TableColumn("Original RMS") { number($0.originalRMS) }
                TableColumn("Aligned RMS") { number($0.alignedRMS) }
                TableColumn(canSeek ? "Playhead" : "Start (s)") { word in
                    if canSeek {
                        Button("Go to Word") { jump(word.startSeconds) }.disabled(word.used == 0)
                    } else {
                        Text(word.startSeconds,format:.number.precision(.fractionLength(3)))
                    }
                }.width(100)
            }.monospacedDigit()
        } else {
            Table(report.channels.sorted { ($0.originalRMS,$0.name) > ($1.originalRMS,$1.name) }) {
                TableColumn("Channel") { Text(verbatim:$0.name) }
                TableColumn("Original RMS") { number($0.originalRMS) }
                TableColumn("Aligned RMS") { number($0.alignedRMS) }
            }.monospacedDigit()
        }
        Text("Every offset uses the same frames. Held poses and frames outside the search window are excluded. A dash means no estimate.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private func number(_ x: Double?) -> some View {
        if let x { Text(x,format:.number.precision(.fractionLength(5))) }
        else { Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("No estimate") }
    }
}

private struct AlignmentCurve: View {
    let scores: [CaptureAlignment.Score]
    let offset: Double?

    var body: some View {
        VStack(spacing:4) {
            Canvas { context,size in
                let high = max(1e-8,scores.map(\.rms).max() ?? 0)
                func x(_ ms: Double) -> CGFloat { (ms+200)/400*size.width }
                func marker(_ ms: Double, color: Color) {
                    context.fill(Path(CGRect(x:x(ms)-0.75,y:0,width:1.5,height:size.height)),with:.color(color))
                }
                marker(0,color:.secondary.opacity(0.6))
                var path = Path()
                for (i,score) in scores.enumerated() {
                    let p = CGPoint(x:x(score.offsetMS),y:2+(1-score.rms/high)*(size.height-4))
                    if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
                }
                context.stroke(path,with:.color(Theme.accent),lineWidth:2)
                if let offset { marker(offset,color:.primary) }
            }.frame(height:62).accessibilityHidden(true)
            HStack {
                Text(verbatim:"−200 ms")
                Spacer()
                Text("RMS by bake offset · lower is better")
                Spacer()
                Text(verbatim:"+200 ms")
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

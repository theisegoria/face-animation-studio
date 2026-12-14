import CompanionFormat
import StudioKit
import SwiftUI

/// Window-local trim marks. Scrubbing always covers the original take so an
/// author can move either mark past a tracking gap without losing context.
struct CaptureRangeControls: View {
    let capture: ImportedCapture
    @Binding var range: ClosedRange<Int>
    @Binding var rejectHolds: Bool
    @Binding var time: Double
    let report: CaptureRangeReport
    @State private var choosingWords = false

    private var frame: Int { capture.nearestFrame(to: time*capture.duration) }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Playback and export").font(.subheadline.weight(.medium))
                Spacer()
                Button("Reset") { range = capture.fullRange }
                    .disabled(range == capture.fullRange)
            }
            HStack {
                Text("Frame \(frame)")
                Spacer()
                Text("\(report.frameCount) frames")
                Text(verbatim: String(format:"%.3f s",Double(report.durationMicroseconds)/1_000_000))
            }
            CaptureRangeBar(held:capture.coverage.held,selection:range,count:capture.frameCount,frame:frame)
                .frame(height:16)
            endpoint(start:true)
            endpoint(start:false)
            if !capture.words.isEmpty {
                Button("Select Words…",systemImage:"text.alignleft") { choosingWords = true }
                    .sheet(isPresented:$choosingWords) {
                        CaptureWordPicker(capture:capture,rejectHolds:rejectHolds) { frames in
                            range = frames
                            time = capture.seconds(at:frames.lowerBound)/capture.duration
                        }
                    }
            }
            HStack {
                Button("Longest span") {
                    if let best = capture.coverage.longest { choose(best) }
                }.disabled(capture.coverage.longest == nil)
                Menu("Other spans") {
                    ForEach(capture.coverage.uninterrupted) { span in
                        Button("\(span.first)–\(span.last) · \(span.count) frames") { choose(span) }
                    }
                }.disabled(capture.coverage.uninterrupted.count < 2)
            }
            LabeledContent("Direct samples",value:String(report.directSamples))
            LabeledContent("Interpolated",value:String(report.interpolatedSamples))
            LabeledContent("Held",value:String(report.heldSamples))
            Toggle("Block exports with held frames",isOn:$rejectHolds)
            if report.heldSamples > 0 {
                Label {
                    if rejectHolds { Text("Select a span without held poses to export.") }
                    else { Text("Amber marks held poses. Export keeps them.") }
                } icon: {
                    Image(systemName:"exclamationmark.triangle")
                }.fixedSize(horizontal:false,vertical:true)
            }
            Text("Frame numbers start at zero and include both ends. Linking copies the complete take.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.controlSize(.small).font(.caption.monospacedDigit())
    }

    private func choose(_ span: CaptureSpan) {
        range = span.frames
        time = capture.seconds(at:span.first)/capture.duration
    }

    private func endpoint(start:Bool) -> some View {
        let limits = start ? 0...(range.upperBound-1) : (range.lowerBound+1)...(capture.frameCount-1)
        let mark = Binding<Int>(get:{ start ? range.lowerBound : range.upperBound },set:{ value in
            let safe = min(limits.upperBound,max(limits.lowerBound,value))
            range = start ? safe...range.upperBound : range.lowerBound...safe
            time = capture.seconds(at:safe)/capture.duration
        })
        let name: LocalizedStringKey = start ? "In frame" : "Out frame"
        let title: LocalizedStringKey = start ? "Set In" : "Set Out"
        let go: LocalizedStringKey = start ? "Go to in frame" : "Go to out frame"
        return HStack {
            Button(title) { mark.wrappedValue = frame }
                .disabled(!limits.contains(frame)).frame(width:59,alignment:.leading)
            TextField(name,value:mark,format:.number.grouping(.never))
                .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            Stepper(value:mark,in:limits) { Text(name) }.labelsHidden()
            Button(go,systemImage:"arrow.right.to.line") {
                time = capture.seconds(at:mark.wrappedValue)/capture.duration
            }.labelStyle(.iconOnly)
        }
    }
}

private struct CaptureWordPicker: View {
    let capture: ImportedCapture
    let rejectHolds: Bool
    let choose: (ClosedRange<Int>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()

    private var frames: ClosedRange<Int>? {
        guard let first = selected.min(), let last = selected.max() else { return nil }
        return try? capture.wordRange(from:first,through:last)
    }

    var body: some View {
        let interval = frames
        let report = interval.flatMap { try? capture.rangeReport($0) }
        VStack(alignment:.leading,spacing:12) {
            Text("Select Words").font(.title2.bold())
            Text("Select one or more timed words. The range includes every word between your first and last selections.")
                .fixedSize(horizontal:false,vertical:true)
            List(capture.words.indices,id:\.self,selection:$selected) { i in
                let marker = capture.words[i]
                HStack {
                    Text(verbatim:"#\(i)").foregroundStyle(.secondary).frame(width:50,alignment:.leading)
                    Text(verbatim:marker.word).lineLimit(1)
                    Spacer()
                    Text(verbatim:String(format:"%.3f – %.3f s",marker.start,marker.end))
                    Text(marker.confidence,format:.percent).frame(width:55,alignment:.trailing)
                        .accessibilityLabel("Recognition confidence")
                }.monospacedDigit().tag(i)
            }.frame(minHeight:190)
            if let report {
                Text("Frames \(report.first)–\(report.last) · \(report.heldSamples) held samples")
                    .monospacedDigit()
                if report.heldSamples > 0 && rejectHolds {
                    Text("This range contains held poses. Export will be blocked.").foregroundStyle(.secondary)
                }
            } else if !selected.isEmpty {
                Text("Choose words with a positive duration within the take.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Word Range") {
                    if let interval { choose(interval); dismiss() }
                }.disabled(report == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:510,height:420)
    }
}

private struct CaptureRangeBar: View {
    let held: [CaptureSpan]
    let selection: ClosedRange<Int>
    let count, frame: Int

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(count)
            func rect(_ range: ClosedRange<Int>) -> CGRect {
                CGRect(x:step*CGFloat(range.lowerBound),y:0,
                       width:max(1,step*CGFloat(range.count)),height:size.height)
            }
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(.secondary.opacity(0.16)))
            context.fill(Path(rect(selection)),with:.color(Theme.accent.opacity(0.72)))
            for gap in held { context.fill(Path(rect(gap.frames)),with:.color(.orange)) }
            let x = step * (CGFloat(frame) + 0.5)
            context.fill(Path(CGRect(x:x-1,y:0,width:2,height:size.height)),with:.color(.primary))
        }
        .clipShape(RoundedRectangle(cornerRadius:3))
        .accessibilityLabel("Export range")
        .accessibilityValue("Frames \(selection.lowerBound) to \(selection.upperBound), playhead \(frame)")
    }
}

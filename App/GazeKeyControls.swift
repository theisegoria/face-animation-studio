import SwiftUI
import StudioKit
import UniformTypeIdentifiers

struct GazeKeyControls: View {
    let document: StudioDocument
    @Binding var time: Double
    let duration: Double
    @Environment(\.undoManager) private var undo
    @State private var editing: Edit?
    @State private var issue: String?

    private struct Edit: Identifiable {
        let id = UUID()
        let cursor: GazeCursor
        let original: [GazeSnapshot]
    }

    private var events: [GazeSnapshot] { document.project.gazeTargets ?? [] }
    private var seconds: Binding<Double> {
        Binding(get: { time * duration }, set: { value in
            guard value.isFinite, duration > 0 else { return }
            time = min(1,max(0,value/duration))
        })
    }

    var body: some View {
        if duration > 0, let cursor = try? GazeCursor(events, at:seconds.wrappedValue) {
            HStack {
                Button("Previous snapshot",systemImage:"backward.end.fill") {
                    if let t = cursor.previousTime { seconds.wrappedValue = t }
                }.labelStyle(.iconOnly).disabled(cursor.previousTime == nil)
                TextField("Gaze time in seconds",value:seconds,format:.number.precision(.fractionLength(0...6)))
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                    .monospacedDigit().labelsHidden()
                Text("s")
                Button("Next snapshot",systemImage:"forward.end.fill") {
                    if let t = cursor.nextTime { seconds.wrappedValue = t }
                }.labelStyle(.iconOnly).disabled((cursor.nextTime ?? .infinity) > duration)
            }
            HStack {
                Button {
                    seconds.wrappedValue = cursor.snapshot.time
                    issue = nil
                    editing = Edit(cursor:cursor,original:events)
                } label: {
                    if cursor.isKey { Text("Edit Snapshot…") } else { Text("Add Snapshot…") }
                }
                Menu("Snapshot Actions",systemImage:"ellipsis.circle") {
                    Button("Release All Targets") {
                        var draft = cursor.snapshot
                        draft.targets.removeAll()
                        do { try commit(cursor.saving(draft),original:events,name:"Release Gaze Targets") }
                        catch { issue = error.localizedDescription }
                    }.disabled(cursor.snapshot.targets.isEmpty)
                    Button("Delete Snapshot") {
                        do { try commit(cursor.deleting(),original:events,name:"Delete Gaze Snapshot") }
                        catch { issue = error.localizedDescription }
                    }.disabled(!cursor.isKey)
                    Divider()
                    Button("Export Targets…",action:export).disabled(events.isEmpty)
                }.labelStyle(.iconOnly).fixedSize()
            }
            .sheet(item:$editing) { edit in
                GazeSnapshotSheet(cursor:edit.cursor) { updated in
                    try commit(updated,original:edit.original,name:"Edit Gaze Snapshot")
                }
            }
            if let issue {
                Label(issue,systemImage:"exclamationmark.triangle").font(.caption)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private func commit(_ keys: [GazeSnapshot], original: [GazeSnapshot], name: String) throws {
        guard original == events else { throw StudioError("The targets changed. Reopen this snapshot.") }
        var next = document.project
        next.gazeTargets = keys.isEmpty ? nil : keys
        document.change(next,undo:undo,name:name)
        guard document.project == next else {
            throw StudioError(document.historyIssue ?? "Could not save the gaze edit.")
        }
        issue = nil
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Gaze.targets.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try GazeSnapshot.encoded(events).write(to:url,options:.atomic)
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

private struct GazeSnapshotSheet: View {
    let cursor: GazeCursor
    let commit: ([GazeSnapshot]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: GazeSnapshot
    @State private var selected = 0
    @State private var issue: String?

    init(cursor: GazeCursor, commit: @escaping ([GazeSnapshot]) throws -> Void) {
        self.cursor = cursor
        self.commit = commit
        _draft = State(initialValue:cursor.snapshot)
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Text("Gaze Snapshot").font(.title2.bold())
                Spacer()
                Text(draft.time,format:.number.precision(.fractionLength(0...6))).monospacedDigit()
                Text("s")
            }
            Text("Positions use world coordinates. Positive X points to the character’s left, Y up and Z forward.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Picker("Target",selection:$selected) {
                    if draft.targets.isEmpty { Text("No targets").tag(0) }
                    ForEach(draft.targets.indices,id:\.self) { i in
                        Text(verbatim:"#\(draft.targets[i].id)").tag(i)
                    }
                }.disabled(draft.targets.isEmpty)
                Button("Add Target",systemImage:"plus",action:add).disabled(draft.targets.count >= 8)
                Button("Remove Target",systemImage:"minus") {
                    guard draft.targets.indices.contains(selected) else { return }
                    draft.targets.remove(at:selected)
                    selected = max(0,min(selected,draft.targets.count-1))
                }.disabled(draft.targets.isEmpty)
            }
            if draft.targets.indices.contains(selected) {
                GazeTargetFields(target:binding(at:selected)).id(selected)
            } else {
                Text("An empty snapshot releases attention until the next snapshot.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Toggle("Specify the head transform",isOn:Binding(get:{ draft.head != nil },set:{ enabled in
                draft.head = enabled ? HeadTransform() : nil
            }))
            if let head = Binding($draft.head) {
                GazeVectorFields(title:"Head position (m)",values:head.position)
                GazeVectorFields(title:"Rotation (°)",values:head.rotation,scale:180 / .pi)
            } else {
                Text("To hold a single central target straight ahead, specify an identity transform.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue {
                Label(issue,systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                Text("Changes last until the next snapshot.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Snapshot") {
                    do {
                        try commit(cursor.saving(draft))
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:535)
    }

    /// A text field may resign focus as its target is removed. Ignore a final
    /// write through a retired binding rather than editing the next target.
    private func binding(at index: Int) -> Binding<GazeTarget> {
        let original = draft.targets[index]
        return Binding(get: {
            draft.targets.indices.contains(index) ? draft.targets[index] : original
        }, set: { target in
            guard draft.targets.indices.contains(index), selected == index,
                  draft.targets[index].id == original.id else { return }
            draft.targets[index] = target
        })
    }

    private func add() {
        do {
            try draft.addTarget()
            selected = draft.targets.count - 1
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}

private struct GazeTargetFields: View {
    @Binding var target: GazeTarget
    var body: some View {
        HStack {
            TextField("ID",value:$target.id,format:.number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(maxWidth:130)
            Slider(value:$target.salience,in:0...1) { Text("Salience") }
            Text(target.salience,format:.percent).monospacedDigit().frame(width:48)
        }
        GazeVectorFields(title:"Position (m)",values:$target.position)
        GazeVectorFields(title:"Velocity (m/s)",values:$target.velocity)
    }
}

private struct GazeVectorFields: View {
    let title: LocalizedStringKey
    @Binding var values: SIMD3<Double>
    var scale = 1.0

    var body: some View {
        HStack {
            Text(title).frame(width:130,alignment:.leading)
            ForEach(0..<3,id:\.self) { i in
                let axis = ["X","Y","Z"][i]
                TextField(axis,value:Binding(get:{ values[i] * scale },set:{ values[i] = $0 / scale }),
                          format:.number.grouping(.never).precision(.fractionLength(0...6)))
                    .accessibilityLabel(Text("\(Text(title)) \(axis)"))
            }
        }.textFieldStyle(.roundedBorder).monospacedDigit()
    }
}

import AppKit
import SwiftUI

struct RecordingDownloadDraft: Identifiable {
    let id = UUID()
    let camera: Camera
    let recordings: [Recording]
    let clock: RecordingClock
    let bounds: ClosedRange<Date>
    let start: Date
    let end: Date

    init?(camera: Camera, recordings: [Recording], clock: RecordingClock,
          windowStart: Date, windowEnd: Date, playhead: Date) {
        guard let earliest = recordings.map(\.start).min(), let latest = recordings.map(\.end).max() else { return nil }
        let lower = Date(timeIntervalSince1970: max(earliest, windowStart).timeIntervalSince1970.rounded(.up))
        let upper = Date(timeIntervalSince1970: min(latest, windowEnd).timeIntervalSince1970.rounded(.down))
        guard upper.timeIntervalSince(lower) >= 1 else { return nil }
        let playable = RecordingTimeline.seekTarget(for: playhead, recordings: recordings)?.time ?? lower
        let displayedTime = Date(timeIntervalSince1970: playable.timeIntervalSince1970.rounded(.down))
        let from = min(max(displayedTime, lower), upper.addingTimeInterval(-1))
        self.camera = camera
        self.recordings = recordings
        self.clock = clock
        bounds = lower...upper
        start = from
        end = min(from.addingTimeInterval(60), upper)
    }
}

struct RecordingDownloadSheet: View {
    let draft: RecordingDownloadDraft
    let onSave: ([RecordingDownloadPart], URL) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    @State private var saveError: String?

    init(draft: RecordingDownloadDraft, onSave: @escaping ([RecordingDownloadPart], URL) throws -> Void) {
        self.draft = draft
        self.onSave = onSave
        _start = State(initialValue: draft.start)
        _end = State(initialValue: draft.end)
    }

    var body: some View {
        let plan = Result { try RecordingDownload.plan(start: start, end: end, recordings: draft.recordings, clock: draft.clock) }
        VStack(alignment: .leading, spacing: 14) {
            Text("Download Recording").font(.title2.weight(.semibold))
            Text(draft.camera.name.isEmpty ? "Channel \(draft.camera.channelNumber)" : draft.camera.name)
                .foregroundStyle(.secondary)
            Form {
                LabeledContent("From") {
                    RecordingTimePicker(selection: $start, bounds: draft.bounds, clock: draft.clock)
                        .accessibilityLabel("From")
                }
                LabeledContent("To") {
                    RecordingTimePicker(selection: $end, bounds: draft.bounds, clock: draft.clock)
                        .accessibilityLabel("To")
                }
            }
            if let saveError {
                Text(saveError).foregroundStyle(.red)
            } else {
                switch plan {
                case .success(let clips):
                    Text(summary(for: clips)).foregroundStyle(.secondary)
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save MP4…") {
                    if let clips = try? plan.get() { chooseFile(clips) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled((try? plan.get()) == nil)
            }
        }
        .padding(22)
        .frame(width: 455)
    }

    private func summary(for clips: [RecordingDownloadPart]) -> String {
        let duration = clips.reduce(0) { $0 + $1.duration }
        let formatted = Duration.seconds(duration).formatted(.time(pattern: .hourMinuteSecond))
        return end.timeIntervalSince(start) - duration > 1
            ? "\(formatted) of recorded video · MP4 · Gaps skipped"
            : "\(formatted) of recorded video · MP4"
    }

    private func chooseFile(_ clips: [RecordingDownloadPart]) {
        guard let firstClip = clips.first else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = draft.clock.displayTimeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let camera = draft.camera.name.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(camera.isEmpty ? "Recording" : camera) \(formatter.string(from: firstClip.start)).mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try onSave(clips, url)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

private struct RecordingTimePicker: NSViewRepresentable {
    @Binding var selection: Date
    let bounds: ClosedRange<Date>
    let clock: RecordingClock

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        picker.calendar = clock.calendar
        picker.timeZone = clock.displayTimeZone
        picker.minDate = bounds.lowerBound
        picker.maxDate = bounds.upperBound
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.selection = $selection
        if picker.dateValue != selection { picker.dateValue = selection }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    final class Coordinator: NSObject {
        var selection: Binding<Date>

        init(selection: Binding<Date>) { self.selection = selection }

        @objc func changed(_ picker: NSDatePicker) { selection.wrappedValue = picker.dateValue }
    }
}

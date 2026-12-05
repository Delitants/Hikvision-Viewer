import AppKit
import SwiftUI

struct RecordingPlaybackControls: View {
    @ObservedObject var player: VLCPlayer
    let hasRecordings: Bool
    let onPlayPause: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(player.isActive && !player.isPaused ? "Pause" : "Play",
                   systemImage: player.isActive && !player.isPaused ? "pause.fill" : "play.fill", action: onPlayPause)
                .buttonStyle(.borderedProminent)
                .disabled(!hasRecordings && !player.isActive)
            Button("Stop", systemImage: "stop.fill", action: onStop)
                .buttonStyle(.bordered)
                .disabled(!player.isActive)
            if player.isBuffering {
                ProgressView().controlSize(.small)
                    .accessibilityHidden(true)
                Text("Buffering…").font(.callout).foregroundStyle(.secondary)
            } else if player.isActive {
                Text(player.isPaused ? "Paused" : "Playing")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .controlSize(.large)
    }
}

struct RecordingTimelineView: View {
    let start: Date
    let end: Date
    let recordings: [Recording]
    let timeZone: TimeZone
    @Binding var selectedTime: Date
    let onSeek: (Date) -> Void
    @State private var span: TimeInterval = 86400
    @State private var showingPosition = false
    @State private var positionDate = Date()
    @State private var positionClock = "00:00:00"

    private func label(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM/dd/yyyy, h:mm:ss a"
        return formatter.string(from: date)
    }

    private var position: Date? {
        let values = positionClock.split(separator: ":").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard values.count == 3, (0...23).contains(values[0]), (0...59).contains(values[1]), (0...59).contains(values[2]),
              let time = calendar.date(bySettingHour: values[0], minute: values[1], second: values[2], of: positionDate),
              time >= start, time < end else { return nil }
        return time
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label {
                    Text("Recorded video")
                } icon: {
                    Image(systemName: "rectangle.fill").foregroundStyle(Color(nsColor: .recordingBand))
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.86))
                if recordings.contains(where: { $0.kind == .event }) {
                    Label("Event", systemImage: "rectangle.fill").font(.caption).foregroundStyle(.orange)
                }
                Spacer(minLength: 8)
                Button { span = min(7 * 86400, span * 2) } label: {
                    zoomIcon("minus.magnifyingglass")
                }
                    .disabled(span >= 7 * 86400).help("Zoom out timeline").accessibilityLabel("Zoom out timeline")
                Button { span = max(300, span / 2) } label: {
                    zoomIcon("plus.magnifyingglass")
                }
                    .disabled(span <= 300).help("Zoom in timeline").accessibilityLabel("Zoom in timeline")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .overlay(alignment: .center) {
                Button {
                    positionDate = selectedTime
                    let formatter = DateFormatter(); formatter.timeZone = timeZone; formatter.dateFormat = "HH:mm:ss"
                    positionClock = formatter.string(from: selectedTime)
                    showingPosition = true
                } label: {
                    Label(label(for: selectedTime), systemImage: "clock")
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(Color(red: 0.65, green: 0.08, blue: 0.12), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Go to playback time")
                .accessibilityValue(label(for: selectedTime))
                .help("Go to a time in the selected dates")
                .popover(isPresented: $showingPosition) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Go to time").font(.headline)
                        DatePicker("Date", selection: $positionDate, in: start...end.addingTimeInterval(-1), displayedComponents: .date)
                        TextField("Time (HH:mm:ss)", text: $positionClock).textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            Button("Go") { if let position { selectedTime = position; onSeek(position); showingPosition = false } }
                                .buttonStyle(.borderedProminent)
                                .disabled(position == nil || recordings.isEmpty).keyboardShortcut(.defaultAction)
                        }
                    }.padding(18).frame(width: 280)
                        .environment(\.timeZone, timeZone)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            TimelineRuler(start: start, end: end, recordings: recordings, timeZone: timeZone,
                          selectedTime: $selectedTime, span: $span, onSeek: onSeek)
                .frame(height: 94)
        }
        .background(Color(white: 0.055))
    }

    private func zoomIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: 38, height: 34)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }
}

private struct TimelineRuler: NSViewRepresentable {
    let start: Date
    let end: Date
    let recordings: [Recording]
    let timeZone: TimeZone
    @Binding var selectedTime: Date
    @Binding var span: TimeInterval
    let onSeek: (Date) -> Void

    func makeNSView(context: Context) -> TimelineRulerView { TimelineRulerView() }
    func updateNSView(_ view: TimelineRulerView, context: Context) {
        view.start = start; view.end = end; view.recordings = recordings; view.span = span; view.timeZone = timeZone
        if !view.isScrubbing { view.selectedTime = selectedTime }
        view.onPreview = { selectedTime = $0 }
        view.onSeek = onSeek
        view.onZoom = { span = max(300, min(7 * 86400, $0)) }
        view.needsDisplay = true
    }
}

private final class TimelineRulerView: NSView {
    var start = Date(), end = Date().addingTimeInterval(86400), selectedTime = Date()
    var recordings: [Recording] = []
    var timeZone: TimeZone = .current
    var span: TimeInterval = 86400
    var onPreview: ((Date) -> Void)?
    var onSeek: ((Date) -> Void)?
    var onZoom: ((TimeInterval) -> Void)?
    var isScrubbing = false
    private var dragOrigin = NSPoint.zero
    private var dragTime = Date()
    private var wheelSeek: Timer?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var viewport: TimelineViewport { TimelineViewport(start: start, end: end, center: selectedTime, span: span) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.055, alpha: 1).setFill(); bounds.fill()
        let width = bounds.width
        guard width > 0 else { return }
        let scale = viewport
        NSColor(white: 0.14, alpha: 1).setFill(); NSRect(x: 0, y: 40, width: width, height: 38).fill()
        for recording in recordings {
            let left = max(0, scale.fraction(for: max(start, recording.start)) * width)
            let right = min(width, scale.fraction(for: min(end, recording.end)) * width)
            guard right > left else { continue }
            let color: NSColor
            switch recording.kind {
            case .continuous: color = .recordingBand
            case .event: color = .systemOrange
            case .manual: color = .systemGreen
            case .unknown: color = NSColor(white: 0.45, alpha: 1)
            }
            color.setFill(); NSRect(x: left, y: 48, width: right - left, height: 22).fill()
        }
        let step = scale.tickInterval(width: width)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let origin = calendar.startOfDay(for: scale.center)
        let lower = scale.center.addingTimeInterval(-scale.span / 2)
        var tick = origin.addingTimeInterval(floor(lower.timeIntervalSince(origin) / step) * step)
        let format = DateFormatter(); format.timeZone = timeZone; format.dateFormat = step >= 86400 ? "MMM d" : (step < 60 ? "HH:mm:ss" : "HH:mm")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor(white: 0.82, alpha: 1)
        ]
        while tick <= scale.center.addingTimeInterval(scale.span / 2) {
            let x = scale.fraction(for: tick) * width
            if x >= 0 && x <= width {
                NSColor(white: 0.5, alpha: 1).setFill(); NSRect(x: x, y: 28, width: 1, height: 10).fill()
                let label = format.string(from: tick) as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: min(max(2, x - size.width / 2), width - size.width - 2), y: 10), withAttributes: attributes)
                for minor in 1..<4 {
                    let minorX = x + Double(minor) * step / 4 / scale.span * width
                    NSColor(white: 0.25, alpha: 1).setFill(); NSRect(x: minorX, y: 33, width: 1, height: 5).fill()
                }
            }
            tick = tick.addingTimeInterval(step)
        }
        NSColor.systemRed.setFill(); NSRect(x: width / 2 - 1, y: 0, width: 2, height: 84).fill()
        let triangle = NSBezierPath(); triangle.move(to: NSPoint(x: width / 2 - 5, y: 0)); triangle.line(to: NSPoint(x: width / 2 + 5, y: 0)); triangle.line(to: NSPoint(x: width / 2, y: 7)); triangle.close(); triangle.fill()
        if recordings.isEmpty {
            ("Search to show recorded periods" as NSString).draw(at: NSPoint(x: 12, y: 51), withAttributes: attributes)
        }
    }

    private func preview(_ time: Date) {
        selectedTime = min(max(time, start), end.addingTimeInterval(-1))
        onPreview?(selectedTime); needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragOrigin = convert(event.locationInWindow, from: nil); dragTime = selectedTime; isScrubbing = true
    }
    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        preview(dragTime.addingTimeInterval(-(x - dragOrigin.x) / max(1, bounds.width) * span))
    }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if abs(point.x - dragOrigin.x) < 3 { preview(viewport.time(at: point.x / max(1, bounds.width))) }
        isScrubbing = false
        if !recordings.isEmpty { onSeek?(selectedTime) }
    }
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            isScrubbing = true
            preview(selectedTime.addingTimeInterval(-event.scrollingDeltaX / max(1, bounds.width) * span))
            wheelSeek?.invalidate()
            let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.isScrubbing = false
                if !self.recordings.isEmpty { self.onSeek?(self.selectedTime) }
            }
            wheelSeek = timer; RunLoop.main.add(timer, forMode: .common)
        } else { onZoom?(span * (event.scrollingDeltaY > 0 ? 0.8 : 1.25)) }
    }
    override func keyDown(with event: NSEvent) {
        let step: TimeInterval = event.modifierFlags.contains(.shift) ? 60 : 1
        switch event.keyCode {
        case 123: preview(selectedTime.addingTimeInterval(-step)); if !recordings.isEmpty { onSeek?(selectedTime) }
        case 124: preview(selectedTime.addingTimeInterval(step)); if !recordings.isEmpty { onSeek?(selectedTime) }
        default: super.keyDown(with: event)
        }
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Recording timeline" }
    override func accessibilityValue() -> Any? { selectedTime.timeIntervalSince(start) }
    override func accessibilityMinValue() -> Any? { 0 }
    override func accessibilityMaxValue() -> Any? { max(0, end.timeIntervalSince(start) - 1) }
    override func accessibilityValueDescription() -> String? {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter.string(from: selectedTime)
    }
    override func setAccessibilityValue(_ value: Any?) {
        guard let value = value as? NSNumber else { return }
        preview(start.addingTimeInterval(value.doubleValue)); if !recordings.isEmpty { onSeek?(selectedTime) }
    }
    override func accessibilityPerformIncrement() -> Bool { preview(selectedTime.addingTimeInterval(60)); if !recordings.isEmpty { onSeek?(selectedTime) }; return true }
    override func accessibilityPerformDecrement() -> Bool { preview(selectedTime.addingTimeInterval(-60)); if !recordings.isEmpty { onSeek?(selectedTime) }; return true }
    deinit { wheelSeek?.invalidate() }
}

private extension NSColor {
    static let recordingBand = NSColor(red: 0.12, green: 0.46, blue: 0.83, alpha: 1)
}

import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var credentialRecorder: Recorder?
    @State private var editingDevice: Recorder?
    @State private var pendingRemoval: Recorder?
    @State private var showingCalendar = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                if state.mode == .live { liveView }
                else if state.mode == .recordings { recordingsView }
                else { devicesView }
                Divider()
                HStack {
                    Image(systemName: "info.circle")
                    Text(state.status).lineLimit(2)
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .sheet(item: $credentialRecorder) { recorder in
            CredentialsSheet(recorder: recorder) { username, password in
                Task {
                    do {
                        try await state.saveCredentials(username: username, password: password, for: recorder)
                        credentialRecorder = nil
                        if state.mode == .live, let camera = state.selectedCamera { state.show(camera) }
                        else if state.mode == .recordings { await state.search() }
                        else { await state.refreshChannels(for: recorder) }
                    } catch {
                        state.status = error.localizedDescription
                    }
                }
            } onCancel: {
                credentialRecorder = nil
                state.status = "Connection cancelled."
            }
        }
        .sheet(item: $editingDevice) { recorder in
            DeviceEditorSheet(recorder: recorder) { updated in
                if state.recorders.contains(where: { $0.id == updated.id }) { state.updateRecorder(updated) }
                else { state.addDevice(updated) }
                editingDevice = nil
            } onCancel: { editingDevice = nil }
        }
        .confirmationDialog("Remove this device?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Remove Device", role: .destructive) {
                if let pendingRemoval { state.removeDevice(pendingRemoval.id) }
                pendingRemoval = nil
            }
        }
        .onDisappear { state.stopAll() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "video.fill")
                    .foregroundStyle(.tint)
                Text("Cameras").font(.headline)
                Spacer()
            }
            .padding(14)
            List {
                ForEach(state.recorders) { recorder in
                    Section {
                        ForEach(recorder.cameras) { camera in
                            Button {
                                if state.mode == .devices { state.setMode(.live) }
                                state.selectCamera(camera)
                                Task {
                                    if await state.hasPassword(for: camera) {
                                        if state.selectedCamera?.id == camera.id { state.show(camera) }
                                    } else if state.selectedCamera?.id == camera.id {
                                        credentialRecorder = recorder
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "video")
                                        .frame(width: 18)
                                    Text(camera.name.isEmpty ? "Channel \(camera.channelNumber)" : camera.name)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(state.selectedCamera?.id == camera.id ? Color.accentColor.opacity(0.16) : Color.clear)
                        }
                    } header: {
                        HStack {
                            Text(recorder.name.isEmpty ? "Recorder" : recorder.name)
                                .lineLimit(1)
                            Spacer()
                            Button { editingDevice = recorder } label: {
                                Label("Settings", systemImage: "gearshape")
                                    .font(.caption.weight(.semibold))
                                    .frame(minWidth: 90, minHeight: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Settings for \(recorder.name)")
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.selectedCamera?.name ?? "Hikvision Viewer")
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                if let camera = state.selectedCamera, let recorder = state.recorder(for: camera) {
                    Text(recorder.name).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Picker("View", selection: Binding(get: { state.mode }, set: { state.setMode($0) })) {
                ForEach(ViewMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)
            if let camera = state.selectedCamera, let recorder = state.recorder(for: camera) {
                Button("Credentials", systemImage: "key") { credentialRecorder = recorder }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 40)
                    .help("Recorder credentials")
            }
        }
        .padding(14)
    }

    private var liveView: some View {
        VStack(spacing: 10) {
            HStack {
                Picker("Layout", selection: Binding(get: { state.gridCount }, set: { state.setGrid($0) })) {
                    Text("Single").tag(1)
                    Text("Four cameras").tag(4)
                }
                .pickerStyle(.segmented)
                .frame(width: 225)
                Picker("Live stream", selection: Binding(get: { state.liveQuality }, set: { state.setLiveQuality($0) })) {
                    Text("Substream").tag(StreamQuality.sub)
                    Text("Main").tag(StreamQuality.main)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
                .help("Start live video on the substream. If it is unavailable, the app switches to main.")
                Text("Buffer")
                Picker("Live buffer", selection: Binding(get: { state.liveBufferMode }, set: { state.setLiveBufferMode($0) })) {
                    Text("Smooth").tag(LiveBufferMode.smooth)
                    Text("Low delay").tag(LiveBufferMode.responsive)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 130)
                .help("Smooth buffers more video and may reduce short pauses. Low delay starts faster with a shorter live delay.")
                Spacer()
                Button("Stop All", systemImage: "stop.fill") { state.stopLive() }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: state.gridCount == 1 ? 1 : 2), spacing: 8) {
                ForEach(0..<state.gridCount, id: \.self) { index in
                    ZStack(alignment: .bottomLeading) {
                        VLCVideoView(player: state.players[index])
                        if let camera = state.slots[index] {
                            Text(camera.name)
                                .font(.caption.weight(.medium))
                                .padding(6)
                                .background(.black.opacity(0.65))
                                .foregroundStyle(.white)
                                .padding(8)
                        } else {
                            Text("Select a camera")
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(.black)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(state.selectedTile == index ? Color.accentColor : Color.gray.opacity(0.35), lineWidth: 2))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .onTapGesture { state.selectedTile = index }
                }
            }
            .padding(14)
            Spacer(minLength: 0)
        }
    }

    private var recordingsView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    showingCalendar = true
                } label: {
                    Label(dateRangeLabel, systemImage: "calendar")
                }
                .popover(isPresented: $showingCalendar) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Choose dates").font(.headline)
                        Text("Select one day or a range of up to 7 days.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .top, spacing: 18) {
                            DatePicker("From", selection: Binding(get: { state.startDate }, set: { state.setStartDate($0) }), displayedComponents: .date)
                                .datePickerStyle(.graphical)
                            DatePicker("To", selection: Binding(get: { state.endDate }, set: { state.setEndDate($0) }),
                                       in: state.startDate...(state.recordingClock.calendar.date(byAdding: .day, value: 6, to: state.startDate) ?? state.startDate),
                                       displayedComponents: .date)
                                .datePickerStyle(.graphical)
                        }
                        Button("Done") { showingCalendar = false }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(18)
                    .environment(\.timeZone, state.recordingClock.displayTimeZone)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                Button("Search") {
                    guard let camera = state.selectedCamera, let recorder = state.recorder(for: camera) else { return }
                    Task {
                        if await state.hasPassword(for: camera) { await state.search() }
                        else { credentialRecorder = recorder }
                    }
                }
                .disabled(state.selectedCamera == nil || state.isSearching)
                if state.isSearching { ProgressView().controlSize(.small) }
                Spacer()
                Button("Open Video…") { openLocalVideo() }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            VLCVideoView(player: state.playbackPlayer)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .padding(.horizontal, 14)

            HStack {
                Text("Recordings").font(.headline)
                if let note = state.playbackStreamNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                RecordingPlaybackControls(player: state.playbackPlayer, hasRecordings: !state.recordings.isEmpty,
                                          onPlayPause: { state.togglePlayback() }, onStop: { state.stopPlayback() })
            }
            .padding(.horizontal, 14)
            RecordingTimelineView(start: state.startDate, end: state.timelineEnd, recordings: state.recordings,
                                  timeZone: state.recordingClock.displayTimeZone,
                                  selectedTime: $state.selectedTime, onSeek: { state.play(at: $0) })
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
    }

    private var dateRangeLabel: String {
        let formatter = DateFormatter()
        formatter.timeZone = state.recordingClock.displayTimeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        let start = formatter.string(from: state.startDate)
        if state.recordingClock.calendar.isDate(state.startDate, inSameDayAs: state.endDate) { return start }
        return "\(start) – \(formatter.string(from: state.endDate))"
    }

    private func newDevice(host: String = "") -> Recorder {
        let id = UUID().uuidString
        return Recorder(id: id, name: "New Device", host: host, username: "admin", httpPort: 80,
                        rtspPort: 554, useHTTPS: false,
                        cameras: [Camera(id: "manual-\(id)-1", recorderID: id, name: "Camera 1", channelNumber: 1)])
    }

    private var devicesView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Devices").font(.title2.weight(.semibold))
                Spacer()
                Button("Search LAN") { Task { await state.discover() } }.disabled(state.isDiscovering)
                Button("Add Device") { editingDevice = newDevice() }
            }
            if state.isDiscovering { ProgressView("Searching for ONVIF cameras and recorders…") }
            if !state.discoveredHosts.isEmpty {
                Text("Found on LAN").font(.headline)
                ForEach(state.discoveredHosts, id: \.self) { host in
                    HStack {
                        Text(host)
                        Spacer()
                        Button("Add…") { editingDevice = newDevice(host: host) }
                    }
                }
                Divider()
            }
            List {
                ForEach(state.recorders) { recorder in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(recorder.name).font(.headline)
                            Text("\(recorder.host) · \(recorder.cameras.count) cameras")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Camera Names") {
                            Task {
                                if let camera = recorder.cameras.first, await state.hasPassword(for: camera) {
                                    await state.refreshChannels(for: recorder)
                                } else { credentialRecorder = recorder }
                            }
                        }
                        Button("Edit") { editingDevice = recorder }
                        Button(role: .destructive) { pendingRemoval = recorder } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 40)
                        .accessibilityLabel("Remove \(recorder.name)")
                    }
                    .padding(.vertical, 4)
                }
            }
            Text("LAN search uses ONVIF discovery. Devices with discovery disabled can be added by address.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
    }

    private func openLocalVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie]
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { state.openLocalVideo(url) }
    }
}
private struct CredentialsSheet: View {
    let recorder: Recorder
    let onSave: (String, String) -> Void
    let onCancel: () -> Void
    @State private var username: String
    @State private var password = ""

    init(recorder: Recorder, onSave: @escaping (String, String) -> Void, onCancel: @escaping () -> Void) {
        self.recorder = recorder
        self.onSave = onSave
        self.onCancel = onCancel
        _username = State(initialValue: recorder.username)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to \(recorder.name)").font(.title2.weight(.semibold))
            Text("Enter the recorder account. The password is stored in your Mac Keychain.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Username", text: $username)
                SecureField("Password", text: $password)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Connect") { onSave(username, password) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(username.isEmpty || password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

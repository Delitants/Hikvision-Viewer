import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var state = AppState()
    @State private var credentialRecorder: Recorder?
    @State private var editingDevice: Recorder?
    @State private var pendingRemoval: Recorder?
    @State private var showingCalendar = false
    @State private var cameraFilter = ""
    @State private var collapsedRecorders: Set<String> = []
    @State private var setupDevice: DiscoveredHikvisionDevice?
    @State private var downloadDraft: RecordingDownloadDraft?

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
                if let progress = state.downloadProgress {
                    let percentage = progress.fraction.formatted(.percent.precision(.fractionLength(0)))
                    Divider()
                    HStack(spacing: 12) {
                        Text(progress.bytesPerSecond == nil ? "Saving MP4…" : "Downloading recording…")
                        ProgressView(value: progress.fraction)
                            .frame(width: 144)
                            .accessibilityLabel("Recording download progress")
                            .accessibilityValue(percentage)
                        Text(percentage)
                            .monospacedDigit()
                            .frame(minWidth: 34, alignment: .trailing)
                            .accessibilityHidden(true)
                        if let bytesPerSecond = progress.bytesPerSecond {
                            let rate = Int64(bytesPerSecond.rounded()).formatted(.byteCount(style: .decimal, spellsOutZero: false))
                            Text("\(rate)/s")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Download speed")
                                .accessibilityValue(Text("\(rate) per second"))
                        }
                        Spacer()
                        Button("Cancel Download") { state.cancelDownload() }
                            .buttonStyle(.bordered)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                Divider()
                Label(state.status, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .help(state.status)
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
        .sheet(item: $downloadDraft) { draft in
            RecordingDownloadSheet(draft: draft) { parts, url in
                try state.download(parts, camera: draft.camera, to: url)
            }
        }
        .sheet(item: $setupDevice) { device in
            SADPSetupSheet(target: device, state: state)
        }
        .alert(item: $state.downloadNotice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.detail), dismissButton: .default(Text("OK")))
        }
        .confirmationDialog("Remove this device?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Remove Device", role: .destructive) {
                if let pendingRemoval { state.removeDevice(pendingRemoval.id) }
                pendingRemoval = nil
            }
        }
        .onDisappear {
            state.stopAll()
            state.cancelDownload()
        }
    }

    private var sidebar: some View {
        let query = cameraFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFiltering = !query.isEmpty
        let groups = state.recorders.compactMap { recorder -> (recorder: Recorder, cameras: [Camera])? in
            if query.isEmpty || recorder.name.localizedStandardContains(query) {
                return (recorder, recorder.cameras)
            }
            let matches = recorder.cameras.filter { cameraTitle($0).localizedStandardContains(query) }
            return matches.isEmpty ? nil : (recorder, matches)
        }

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Cameras", systemImage: "video.fill")
                    .font(.headline)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Filter cameras", text: $cameraFilter)
                        .textFieldStyle(.plain)
                    if !cameraFilter.isEmpty {
                        Button { cameraFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear camera filter")
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 34)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            }
            .padding(12)
            Divider()
            List {
                if groups.isEmpty {
                    Text(query.isEmpty ? "No devices configured." : "No cameras match.")
                        .foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.recorder.id) { group in
                    let recorder = group.recorder
                    let isExpanded = isFiltering || !collapsedRecorders.contains(recorder.id)
                    Section {
                        sidebarRecorderHeader(recorder, isExpanded: isExpanded, isFiltering: isFiltering)
                        if isExpanded {
                            ForEach(group.cameras) { camera in
                                sidebarCameraRow(camera, recorder: recorder)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func sidebarRecorderHeader(_ recorder: Recorder, isExpanded: Bool, isFiltering: Bool) -> some View {
        let name = recorder.name.isEmpty ? "Recorder" : recorder.name
        let title = HStack(spacing: 6) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
        .help(name)
        return HStack(spacing: 8) {
            if isFiltering || recorder.cameras.isEmpty {
                title
            } else {
                Button {
                    if isExpanded { collapsedRecorders.insert(recorder.id) }
                    else { collapsedRecorders.remove(recorder.id) }
                } label: {
                    title
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            }

            Button { editingDevice = recorder } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 36)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings for \(name)")
            .accessibilityLabel("Settings for \(name)")
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 8))
    }

    private func sidebarCameraRow(_ camera: Camera, recorder: Recorder) -> some View {
        Button {
            if state.mode == .devices { state.setMode(.live) }
            state.selectCamera(camera)
            Task {
                await withCredentials(for: recorder, selectedCamera: camera) { state.show(camera) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "video")
                    .frame(width: 18)
                Text(cameraTitle(camera))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 16)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6)
                .fill(state.selectedCamera?.id == camera.id ? Color.accentColor.opacity(0.16) : .clear)
                .padding(.horizontal, 4)
        )
        .accessibilityAddTraits(state.selectedCamera?.id == camera.id ? .isSelected : [])
    }

    private func cameraTitle(_ camera: Camera) -> String {
        camera.name.isEmpty ? "Channel \(camera.channelNumber)" : camera.name
    }

    @MainActor private func withCredentials(for recorder: Recorder, selectedCamera: Camera? = nil,
                                            perform: () async -> Void) async {
        let credentials = await state.loadCredentials(for: recorder.id)
        guard selectedCamera == nil || state.selectedCamera?.id == selectedCamera?.id else { return }
        switch credentials {
        case .available: await perform()
        case .missing: credentialRecorder = recorder
        case .unavailable: break
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(state.mode == .devices ? "Devices" : state.selectedCamera.map(cameraTitle) ?? state.mode.rawValue)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                if state.mode != .devices, let camera = state.selectedCamera, let recorder = state.recorder(for: camera) {
                    Text(recorder.name).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Picker("View", selection: Binding(get: { state.mode }, set: { state.setMode($0) })) {
                ForEach(ViewMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 292)
            .controlSize(.large)
            if let camera = state.selectedCamera, let recorder = state.recorder(for: camera) {
                Button("Credentials", systemImage: "key") { credentialRecorder = recorder }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .help("Recorder credentials")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 62)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var liveToolbar: some View {
        let layout = Picker("Layout", selection: Binding(get: { state.gridCount }, set: { state.setGrid($0) })) {
            Text("Single").tag(1)
            Text("Four cameras").tag(4)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .help("Live view layout")

        let stream = Picker("Live stream", selection: Binding(get: { state.liveQuality }, set: { state.setLiveQuality($0) })) {
            Text("Substream").tag(StreamQuality.sub)
            Text("Main").tag(StreamQuality.main)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .help("Start live video on the substream. If it is unavailable, the app switches to main.")

        let buffer = HStack(spacing: 6) {
            Text("Buffer").foregroundStyle(.secondary)
            Picker("Live buffer", selection: Binding(get: { state.liveBufferMode }, set: { state.setLiveBufferMode($0) })) {
                Text("Smooth").tag(LiveBufferMode.smooth)
                Text("Low delay").tag(LiveBufferMode.responsive)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .help("Smooth buffers more video and may reduce short pauses. Low delay starts faster with a shorter live delay.")
        }
        .fixedSize(horizontal: true, vertical: false)

        let stop = Button("Stop All", systemImage: "stop.fill") { state.stopLive() }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                layout
                stream
                buffer
                Spacer(minLength: 0)
                stop
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    layout
                    stream
                }
                HStack(spacing: 12) {
                    buffer
                    Spacer(minLength: 0)
                    stop
                }
            }
        }
        .controlSize(.large)
    }

    private var liveView: some View {
        VStack(spacing: 12) {
            liveToolbar
            GeometryReader { geometry in
                let columns = state.gridCount == 1 ? 1 : 2
                let gap: CGFloat = 8
                let totalGap = CGFloat(columns - 1) * gap
                let aspect: CGFloat = 16.0 / 9.0
                let tileWidth = max(1, min(
                    (geometry.size.width - totalGap) / CGFloat(columns),
                    (geometry.size.height - totalGap) / CGFloat(columns) * aspect
                ))

                LazyVGrid(columns: Array(repeating: GridItem(.fixed(tileWidth), spacing: gap), count: columns), spacing: gap) {
                    ForEach(0..<state.gridCount, id: \.self) { index in
                        ZStack(alignment: .bottomLeading) {
                            VLCVideoView(player: state.players[index])
                            if let camera = state.slots[index] {
                                Text(cameraTitle(camera))
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .padding(6)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(.white)
                                    .padding(8)
                            } else {
                                Text("Select a camera")
                                    .foregroundStyle(.white.opacity(0.75))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(width: tileWidth, height: tileWidth / aspect)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(state.selectedTile == index ? Color.accentColor : .white.opacity(0.18), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { state.selectedTile = index }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
    }

    private var recordingsView: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    showingCalendar = true
                } label: {
                    Label(dateRangeLabel, systemImage: "calendar")
                }
                .buttonStyle(.bordered)
                .help("Choose recording dates")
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
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(18)
                    .environment(\.timeZone, state.recordingClock.displayTimeZone)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                Button("Search", systemImage: "magnifyingglass") {
                    guard let camera = state.selectedCamera, let recorder = state.recorder(for: camera) else { return }
                    Task {
                        await withCredentials(for: recorder, selectedCamera: camera) { await state.search() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.selectedCamera == nil || state.isSearching)
                if state.isSearching {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Searching recordings")
                }
                Spacer()
                Button("Download…", systemImage: "arrow.down.to.line") {
                    guard let camera = state.selectedCamera else { return }
                    downloadDraft = RecordingDownloadDraft(camera: camera, recordings: state.recordings,
                                                           clock: state.recordingClock, windowStart: state.startDate,
                                                           windowEnd: state.timelineEnd, playhead: state.selectedTime)
                }
                .buttonStyle(.bordered)
                .disabled(state.recordings.isEmpty || state.downloadProgress != nil)
            }
            .controlSize(.large)

            RecordingStage(
                player: state.playbackPlayer,
                prompt: state.selectedCamera == nil ? "Select a camera" :
                    (state.recordings.isEmpty ? "Search for recordings" : "Choose a time on the timeline")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    RecordingPlaybackControls(player: state.playbackPlayer, hasRecordings: !state.recordings.isEmpty,
                                              onPlayPause: { state.togglePlayback() }, onStop: { state.stopPlayback() })
                    Spacer(minLength: 8)
                    if let note = state.playbackStreamNote {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(note)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                RecordingTimelineView(start: state.startDate, end: state.timelineEnd, recordings: state.recordings,
                                      timeZone: state.recordingClock.displayTimeZone,
                                      selectedTime: $state.selectedTime, onSeek: { state.play(at: $0) })
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary)
                    .allowsHitTesting(false)
            }
        }
        .padding(14)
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

    private func newDevice(host: String = "", name: String = "New Device", httpPort: Int = 80) -> Recorder {
        let id = UUID().uuidString
        return Recorder(id: id, name: name, host: host, username: "admin", httpPort: httpPort,
                        rtspPort: 554, useHTTPS: httpPort == 443,
                        cameras: [Camera(id: "manual-\(id)-1", recorderID: id, name: "Camera 1", channelNumber: 1)])
    }

    private var devicesView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(state.recorders.count == 1 ? "1 configured device" : "\(state.recorders.count) configured devices")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Search LAN", systemImage: "network") { Task { await state.discover() } }
                    .buttonStyle(.bordered)
                    .disabled(state.isDiscovering)
                Button("Add Device", systemImage: "plus") { editingDevice = newDevice() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)

            if state.isDiscovering {
                ProgressView("Searching for cameras and recorders…").controlSize(.small)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(state.recorders) { recorder in
                        deviceRow(recorder)
                    }
                    if state.recorders.isEmpty {
                        Text("Add a recorder or camera to get started.")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                    if !state.discoveredHikvisionDevices.isEmpty || !state.discoveredHosts.isEmpty {
                        Text("Found on LAN").font(.headline).padding(.top, 6)
                        ForEach(state.discoveredHikvisionDevices) { found in
                            hikvisionDiscoveryRow(found)
                        }
                        ForEach(state.discoveredHosts, id: \.self) { host in
                            HStack {
                                Text(host).textSelection(.enabled)
                                Spacer()
                                Button("Add…", systemImage: "plus") { editingDevice = newDevice(host: host) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.large)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
    }

    private func hikvisionDiscoveryRow(_ found: DiscoveredHikvisionDevice) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(found.device.model).font(.headline)
                Text(found.device.address ?? "No IPv4 address")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Text(found.device.activation.title)
                .foregroundStyle(found.device.activation == .inactive ? Color.orange : Color.secondary)
            if found.device.activation == .inactive {
                Button("Activate…", systemImage: "power") {
                    setupDevice = found
                }
            } else if found.device.activation == .active {
                Button("Configure…", systemImage: "gearshape") { setupDevice = found }
            }
            if found.device.activation != .inactive, found.hasLocalAddress, let address = found.device.address {
                Button("Add…", systemImage: "plus") {
                    editingDevice = newDevice(host: address, name: found.device.model, httpPort: found.device.httpPort ?? 80)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(state.isDiscovering)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
    }

    private func deviceRow(_ recorder: Recorder) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "video")
                .foregroundStyle(.tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(recorder.name).font(.headline).lineLimit(1)
                Text("\(recorder.host) · \(recorder.cameras.count) \(recorder.cameras.count == 1 ? "camera" : "cameras")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Camera Names", systemImage: "arrow.clockwise") {
                Task {
                    await withCredentials(for: recorder) { await state.refreshChannels(for: recorder) }
                }
            }
            Button("Edit", systemImage: "gearshape") { editingDevice = recorder }
                .accessibilityLabel("Edit \(recorder.name)")
            Button(role: .destructive) { pendingRemoval = recorder } label: {
                Label("Remove", systemImage: "trash")
            }
            .accessibilityLabel("Remove \(recorder.name)")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
    }
}

private struct RecordingStage: View {
    @ObservedObject var player: VLCPlayer
    let prompt: String

    var body: some View {
        ZStack {
            VLCVideoView(player: player)
            if !player.isActive {
                Label(prompt, systemImage: "film")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.75))
                    .allowsHitTesting(false)
            }
        }
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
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

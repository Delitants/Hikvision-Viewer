import SwiftUI

private struct CameraDraft: Identifiable {
    let id: String
    var name: String
    var number: String
}

struct DeviceEditorSheet: View {
    let recorder: Recorder
    let onSave: (Recorder) -> Void
    let onCancel: () -> Void
    @State private var name: String
    @State private var host: String
    @State private var username: String
    @State private var httpPort: String
    @State private var rtspPort: String
    @State private var useHTTPS: Bool
    @State private var recordingTimeSetting: RecordingTimeSetting
    @State private var recordingTimeZoneID: String
    @State private var cameras: [CameraDraft]

    init(recorder: Recorder, onSave: @escaping (Recorder) -> Void, onCancel: @escaping () -> Void) {
        self.recorder = recorder
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: recorder.name)
        _host = State(initialValue: recorder.host)
        _username = State(initialValue: recorder.username)
        _httpPort = State(initialValue: String(recorder.httpPort))
        _rtspPort = State(initialValue: String(recorder.rtspPort))
        _useHTTPS = State(initialValue: recorder.useHTTPS)
        _recordingTimeSetting = State(initialValue: recorder.recordingTimeSetting ?? .automatic)
        _recordingTimeZoneID = State(initialValue: recorder.recordingTimeZoneID ?? TimeZone.current.identifier)
        _cameras = State(initialValue: recorder.cameras.map {
            CameraDraft(id: $0.id, name: $0.name, number: String($0.channelNumber))
        })
    }

    private var valid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        (1...65535).contains(Int(httpPort) ?? 0) && (1...65535).contains(Int(rtspPort) ?? 0) &&
        !cameras.isEmpty && cameras.allSatisfy { (1...999).contains(Int($0.number) ?? 0) } &&
        Set(cameras.compactMap { Int($0.number) }).count == cameras.count &&
        (recordingTimeSetting != .recorderLocal || TimeZone(identifier: recordingTimeZoneID) != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Device Configuration").font(.title2.weight(.semibold))
            Form {
                TextField("Name", text: $name)
                TextField("Address", text: $host)
                TextField("Username", text: $username)
                Toggle("Use HTTPS for recording search", isOn: $useHTTPS)
                TextField("HTTP(S) port", text: $httpPort)
                TextField("RTSP port", text: $rtspPort)
                Picker("Recording timestamps", selection: $recordingTimeSetting) {
                    Text("Automatic").tag(RecordingTimeSetting.automatic)
                    Text("Standard UTC").tag(RecordingTimeSetting.standardUTC)
                    Text("Recorder local clock").tag(RecordingTimeSetting.recorderLocal)
                }
                if recordingTimeSetting == .recorderLocal {
                    TextField("Recorder time zone", text: $recordingTimeZoneID)
                        .help("Enter a time zone such as Pacific/Honolulu. This keeps playback dates aligned if this Mac changes time zone.")
                }
            }
            HStack {
                Text("Cameras").font(.headline)
                Spacer()
                Button("Add Camera") {
                    let next = (cameras.compactMap { Int($0.number) }.max() ?? 0) + 1
                    cameras.append(CameraDraft(id: "manual-\(recorder.id)-\(next)", name: "Camera \(next)", number: String(next)))
                }
            }
            ScrollView {
                VStack {
                    ForEach($cameras) { $camera in
                        HStack {
                            TextField("Camera name", text: $camera.name)
                            TextField("Channel", text: $camera.number).frame(width: 75)
                            Button { cameras.removeAll { $0.id == camera.id } } label: {
                                Image(systemName: "minus.circle")
                                    .font(.title3)
                                    .frame(width: 44, height: 36)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Remove \(camera.name)")
                        }
                    }
                }
            }
            .frame(maxHeight: 170)
            Text("NVR channels can also be retrieved from the device after connecting.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    let entries = cameras.compactMap { row -> Camera? in
                        guard let number = Int(row.number) else { return nil }
                        return Camera(id: row.id, recorderID: recorder.id, name: row.name, channelNumber: number)
                    }
                    var updated = Recorder(id: recorder.id, name: name.isEmpty ? host : name,
                                           host: host.trimmingCharacters(in: .whitespaces), username: username,
                                           httpPort: Int(httpPort) ?? 80, rtspPort: Int(rtspPort) ?? 554,
                                           useHTTPS: useHTTPS, cameras: entries)
                    updated.recordingTimeSetting = recordingTimeSetting
                    updated.recordingTimeZoneID = recordingTimeSetting == .recorderLocal ? recordingTimeZoneID : nil
                    onSave(updated)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}

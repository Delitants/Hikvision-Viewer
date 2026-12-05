import Foundation
import SwiftUI

enum ViewMode: String, CaseIterable, Identifiable {
    case live = "Live View"
    case recordings = "Recordings"
    case devices = "Devices"
    var id: String { rawValue }
}

enum RecorderCredentialStatus { case available, missing, unavailable }

struct RecordingDownloadNotice: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
}

@MainActor final class AppState: ObservableObject {
    @Published var recorders: [Recorder] = []
    @Published var selectedCamera: Camera?
    @Published var mode: ViewMode = .live
    @Published var gridCount = 1
    @Published var liveQuality: StreamQuality = .sub
    @Published var liveBufferMode: LiveBufferMode = .responsive
    @Published var selectedTile = 0
    @Published var slots: [Camera?] = Array(repeating: nil, count: 4)
    @Published var recordings: [Recording] = []
    @Published var startDate = Calendar.current.startOfDay(for: Date())
    @Published var endDate = Calendar.current.startOfDay(for: Date())
    @Published var selectedTime = Date()
    @Published var recordingClock: RecordingClock = .utc
    @Published var isSearching = false
    @Published var isDiscovering = false
    @Published var discoveredHosts: [String] = []
    @Published private(set) var discoveredHikvisionDevices: [DiscoveredHikvisionDevice] = []
    @Published var status = "Select a camera to begin."
    @Published var playbackStreamNote: String?
    @Published private(set) var downloadProgress: RecordingDownloadProgress?
    @Published var downloadNotice: RecordingDownloadNotice?

    let players: [VLCPlayer] = (0..<4).map { _ in VLCPlayer() }
    let playbackPlayer = VLCPlayer()
    private var passwords: [String: String] = [:]
    private var recorderClocks: [String: RecordingClock] = [:]
    private var searchID = UUID()
    private var playbackID = UUID()
    private var downloadTask: Task<Void, Never>?

    private static var settingsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Camera View", isDirectory: true)
            .appendingPathComponent("recorders.json")
    }

    init() {
        do {
            let legacy = "/Applications/iVMS-4200.app/Contents/MacOS/Device"
            if FileManager.default.fileExists(atPath: Self.settingsURL.path) {
                recorders = try JSONDecoder().decode([Recorder].self, from: Data(contentsOf: Self.settingsURL))
                if !UserDefaults.standard.bool(forKey: "importedDigitalChannelMappingV1"),
                   let imported = try? LegacyImporter.load(from: legacy) {
                    let importedCameras = Dictionary(uniqueKeysWithValues: imported.map { ($0.id, $0.cameras) })
                    recorders = recorders.map { recorder in
                        var mapped = Recorder(id: recorder.id, name: recorder.name, host: recorder.host, username: recorder.username,
                                              httpPort: recorder.httpPort, rtspPort: recorder.rtspPort, useHTTPS: recorder.useHTTPS,
                                              cameras: importedCameras[recorder.id] ?? recorder.cameras)
                        mapped.recordingTimeSetting = recorder.recordingTimeSetting
                        mapped.recordingTimeZoneID = recorder.recordingTimeZoneID
                        return mapped
                    }
                    try persist()
                    UserDefaults.standard.set(true, forKey: "importedDigitalChannelMappingV1")
                }
            } else {
                recorders = try LegacyImporter.load(from: legacy)
                try persist()
                UserDefaults.standard.set(true, forKey: "importedDigitalChannelMappingV1")
            }
            if recorders.isEmpty { status = "No cameras found in iVMS-4200." }
            else { selectedCamera = recorders.first?.cameras.first }
        } catch {
            status = "Could not import the saved iVMS-4200 camera list."
        }
        if !playbackPlayer.isAvailable { status = "Install VLC in /Applications to play video." }
    }

    func recorder(for camera: Camera) -> Recorder? { recorders.first { $0.id == camera.recorderID } }
    func loadCredentials(for recorderID: String) async -> RecorderCredentialStatus {
        if passwords[recorderID] != nil { return .available }
        status = "Unlocking recorder password in Keychain…"
        do {
            let password = try await SecretStore.shared.password(for: recorderID)
            if passwords[recorderID] == nil { passwords[recorderID] = password }
            return passwords[recorderID] == nil ? .missing : .available
        } catch {
            if passwords[recorderID] != nil { return .available }
            status = error.localizedDescription
            return .unavailable
        }
    }

    func saveCredentials(username: String, password: String, for recorder: Recorder) async throws {
        let recorderID = recorder.id
        try await SecretStore.shared.save(password, for: recorderID)
        passwords[recorderID] = password
        let updated = Recorder(id: recorder.id, name: recorder.name, host: recorder.host, username: username,
                               httpPort: recorder.httpPort, rtspPort: recorder.rtspPort, useHTTPS: recorder.useHTTPS,
                               cameras: recorder.cameras)
        var saved = updated
        saved.recordingTimeSetting = recorder.recordingTimeSetting
        saved.recordingTimeZoneID = recorder.recordingTimeZoneID
        replace(saved)
    }

    func updateRecorder(_ recorder: Recorder) {
        replace(recorder)
        if selectedCamera?.recorderID == recorder.id, mode == .recordings {
            useRecordingClock(configuredClock(for: recorder))
            invalidateRecordings()
        }
    }

    func addDevice(_ recorder: Recorder) {
        guard !recorders.contains(where: { $0.host == recorder.host && $0.httpPort == recorder.httpPort }) else {
            status = "That device is already configured."
            return
        }
        recorders.append(recorder)
        try? persist()
        status = "Added \(recorder.name). Enter its credentials to retrieve camera names."
    }

    func removeDevice(_ id: String) {
        guard let index = recorders.firstIndex(where: { $0.id == id }) else { return }
        let device = recorders.remove(at: index)
        if selectedCamera?.recorderID == id { selectedCamera = nil; stopAll() }
        passwords[id] = nil
        try? persist()
        status = "Removed \(device.name)."
    }

    func refreshChannels(for recorder: Recorder) async {
        guard let current = recorders.first(where: { $0.id == recorder.id }),
              let password = passwords[recorder.id] else { return }
        do {
            let channels = try await ISAPIClient.channels(recorder: current, password: password)
            guard !channels.isEmpty else { status = "No camera channels were reported by this device."; return }
            let cameras = channels.map { channel in
                Camera(id: "manual-\(recorder.id)-\(channel.number)", recorderID: recorder.id,
                       name: channel.name, channelNumber: channel.number)
            }
            var updated = Recorder(id: current.id, name: current.name, host: current.host, username: current.username,
                                   httpPort: current.httpPort, rtspPort: current.rtspPort, useHTTPS: current.useHTTPS,
                                   cameras: cameras)
            updated.recordingTimeSetting = current.recordingTimeSetting
            updated.recordingTimeZoneID = current.recordingTimeZoneID
            replace(updated)
            if selectedCamera?.recorderID == current.id {
                let selectedNumber = selectedCamera?.channelNumber
                selectedCamera = cameras.first(where: { $0.channelNumber == selectedNumber }) ?? cameras.first
            }
            status = "Retrieved \(cameras.count) camera names from \(current.name)."
        } catch { status = "Could not retrieve camera names: \(error.localizedDescription)" }
    }

    func discover() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        defer { isDiscovering = false }
        status = "Searching the local network…"
        async let onvif = LANDiscovery.search()
        async let sadp = SADPDiscovery.search()
        let (hosts, hikvision) = await (onvif, sadp)
        let hikvisionAddresses = Set(hikvision.compactMap(\.device.address))
        discoveredHosts = hosts.filter { !hikvisionAddresses.contains($0) }
        discoveredHikvisionDevices = sortedDiscovery(hikvision)
        let count = discoveredHosts.count + hikvision.count
        status = count == 0
            ? "No devices replied. Check the camera connection and Hikvision Viewer’s Local Network access."
            : "Found \(count) \(count == 1 ? "device" : "devices")."
    }

    func updateDiscovery(_ found: DiscoveredHikvisionDevice) {
        var devices = discoveredHikvisionDevices.filter { $0.id != found.id }
        devices.append(found)
        discoveredHikvisionDevices = sortedDiscovery(devices)
        if let address = found.device.address { discoveredHosts.removeAll { $0 == address } }
    }

    private func sortedDiscovery(_ devices: [DiscoveredHikvisionDevice]) -> [DiscoveredHikvisionDevice] {
        devices.sorted { left, right in
            let leftInactive = left.device.activation == .inactive
            let rightInactive = right.device.activation == .inactive
            if leftInactive != rightInactive { return leftInactive }
            let order = left.device.model.localizedStandardCompare(right.device.model)
            return order == .orderedSame ? left.id < right.id : order == .orderedAscending
        }
    }

    private func replace(_ recorder: Recorder) {
        guard let index = recorders.firstIndex(where: { $0.id == recorder.id }) else { return }
        recorderClocks[recorder.id] = nil
        recorders[index] = recorder
        do { try persist() }
        catch { status = "Could not save recorder settings." }
    }

    private func persist() throws {
        let file = Self.settingsURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(recorders)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func setMode(_ mode: ViewMode) {
        self.mode = mode
        if mode == .recordings, let camera = selectedCamera, let recorder = recorder(for: camera) {
            useRecordingClock(configuredClock(for: recorder))
        }
        if mode != .live { stopLive() }
        if mode != .recordings { playbackID = UUID(); playbackStreamNote = nil; playbackPlayer.stop() }
    }

    func setGrid(_ count: Int) {
        guard count == 1 || count == 4 else { return }
        gridCount = count
        selectedTile = 0
        if count == 1 {
            for index in 1..<4 { players[index].stop(); slots[index] = nil }
        }
        for index in 0..<count {
            if let camera = slots[index] { start(camera, in: index) }
        }
    }

    func setLiveQuality(_ quality: StreamQuality) {
        guard liveQuality != quality else { return }
        liveQuality = quality
        guard mode == .live else { return }
        for index in 0..<gridCount {
            if players[index].isActive, let camera = slots[index] { start(camera, in: index) }
        }
    }

    func setLiveBufferMode(_ bufferMode: LiveBufferMode) {
        guard liveBufferMode != bufferMode else { return }
        liveBufferMode = bufferMode
        guard mode == .live else { return }
        for index in 0..<gridCount {
            if players[index].isActive, let camera = slots[index] { start(camera, in: index) }
        }
    }

    func show(_ camera: Camera) {
        selectedCamera = camera
        guard mode == .live else { return }
        start(camera, in: selectedTile)
        selectedTile = (selectedTile + 1) % gridCount
    }

    func selectCamera(_ camera: Camera) {
        if selectedCamera?.id != camera.id, mode == .recordings {
            if let recorder = recorder(for: camera) { useRecordingClock(configuredClock(for: recorder)) }
            invalidateRecordings()
            status = "Search recordings for this camera."
        }
        selectedCamera = camera
    }

    private func start(_ camera: Camera, in index: Int) {
        guard let recorder = recorder(for: camera), let password = passwords[recorder.id] else {
            status = "Enter the recorder password to play video."
            return
        }
        guard let main = CameraURLs.live(host: recorder.host, port: recorder.rtspPort, channel: camera.channelNumber,
                                         quality: .main, username: recorder.username, password: password) else {
            status = "The recorder address is invalid."
            return
        }
        let sub = liveQuality == .sub
            ? CameraURLs.live(host: recorder.host, port: recorder.rtspPort, channel: camera.channelNumber,
                              quality: .sub, username: recorder.username, password: password)
            : nil
        slots[index] = camera
        let player = players[index]
        let started = player.playLive(main: main, sub: sub, bufferMode: liveBufferMode)
        player.onStreamQuality = { [weak self] actual in
            if actual == .main { self?.status = "\(camera.name): substream stalled or unavailable; trying main stream." }
        }
        player.onLiveState = { [weak self] liveState in
            guard let self, self.slots[index]?.id == camera.id, self.mode == .live else { return }
            let quality = self.players[index].streamQuality == .sub ? "substream" : "main stream"
            self.status = liveState == .playing ? "\(camera.name): Live on \(quality)."
                                                : "\(camera.name): Buffering \(quality)…"
        }
        status = started ? "Connecting to \(camera.name) (\(player.streamQuality == .sub ? "substream" : "main stream"))…"
                         : "Could not start the video player."
    }

    func stopLive() {
        players.forEach { $0.stop() }
        if mode == .live { status = "Live view stopped." }
    }

    func stopAll() {
        stopLive()
        playbackID = UUID()
        playbackStreamNote = nil
        playbackPlayer.stop()
    }

    private func configuredClock(for recorder: Recorder) -> RecordingClock {
        RecordingClock.resolve(setting: recorder.recordingTimeSetting,
                               timeZoneID: recorder.recordingTimeZoneID,
                               recentEnd: nil, now: Date(), previous: recorderClocks[recorder.id])
    }

    private func useRecordingClock(_ clock: RecordingClock) {
        guard recordingClock != clock else { return }
        let oldCalendar = recordingClock.calendar
        let newCalendar = clock.calendar
        let startParts = oldCalendar.dateComponents([.year, .month, .day], from: startDate)
        let endParts = oldCalendar.dateComponents([.year, .month, .day], from: endDate)
        recordingClock = clock
        startDate = newCalendar.date(from: startParts) ?? startDate
        endDate = newCalendar.date(from: endParts) ?? endDate
        selectedTime = startDate
    }

    var timelineEnd: Date {
        recordingClock.calendar.date(byAdding: .day, value: 1,
                                     to: recordingClock.calendar.startOfDay(for: endDate)) ?? endDate
    }

    private func invalidateRecordings() {
        searchID = UUID()
        playbackID = UUID()
        playbackStreamNote = nil
        isSearching = false
        selectedTime = startDate
        recordings = []
        playbackPlayer.stop()
    }

    func setStartDate(_ date: Date) {
        let calendar = recordingClock.calendar
        startDate = calendar.startOfDay(for: date)
        let latest = calendar.date(byAdding: .day, value: 6, to: startDate) ?? startDate
        endDate = min(max(endDate, startDate), latest)
        invalidateRecordings()
        status = "Dates changed. Search recordings."
    }

    func setEndDate(_ date: Date) {
        let calendar = recordingClock.calendar
        let latest = calendar.date(byAdding: .day, value: 6, to: startDate) ?? startDate
        endDate = min(max(calendar.startOfDay(for: date), startDate), latest)
        invalidateRecordings()
        status = "Dates changed. Search recordings."
    }

    func search() async {
        guard let camera = selectedCamera, let recorder = recorder(for: camera),
              let password = passwords[recorder.id] else {
            status = "Enter the recorder password to search recordings."
            return
        }
        let requestID = UUID()
        searchID = requestID
        playbackID = UUID()
        playbackStreamNote = nil
        playbackPlayer.stop()
        isSearching = true
        recordings = []
        status = "Searching recordings…"
        defer { if searchID == requestID { isSearching = false } }
        do {
            var recentEnd: Date?
            if (recorder.recordingTimeSetting ?? .automatic) == .automatic {
                status = "Checking recorder time…"
                let now = Date()
                for day in RecordingClock.probeDays(now: now) {
                    let probe: [Recording]
                    do {
                        probe = try await ISAPIClient.search(recorder: recorder, camera: camera,
                                                             password: password, on: day, clock: .utc)
                    } catch { break }
                    guard searchID == requestID else { return }
                    if let lastEnd = probe.map(\.end).max(),
                       RecordingClock.infer(lastEnd: lastEnd, now: Date(), queryDay: day) != nil {
                        recentEnd = lastEnd
                        break
                    }
                }
            }
            let clock = RecordingClock.resolve(setting: recorder.recordingTimeSetting,
                                               timeZoneID: recorder.recordingTimeZoneID,
                                               recentEnd: recentEnd, now: Date(),
                                               previous: recorderClocks[recorder.id])
            recorderClocks[recorder.id] = clock
            useRecordingClock(clock)
            guard let days = RecordingWindow.days(start: startDate, end: endDate, calendar: clock.calendar) else {
                status = "Choose no more than seven calendar days."
                return
            }
            var found: [Recording] = []
            for (index, day) in days.enumerated() {
                status = "Searching day \(index + 1) of \(days.count)…"
                found += try await ISAPIClient.search(recorder: recorder, camera: camera, password: password, on: day,
                                                      clock: clock)
                guard searchID == requestID else { return }
            }
            recordings = Array(Set(found)).sorted { $0.start < $1.start }
            selectedTime = max(recordings.first?.start ?? startDate, startDate)
            status = recordings.isEmpty ? "No recordings found for this range." : "Found \(recordings.count) recording segments."
        } catch {
            guard searchID == requestID else { return }
            status = error.localizedDescription
        }
    }

    func play(at time: Date) {
        guard let target = RecordingTimeline.seekTarget(for: time, recordings: recordings) else {
            status = "Search for recordings first."
            return
        }
        selectedTime = target.time
        let offset = target.time.timeIntervalSince(target.recording.start)
        let clock = recordingClock
        let playbackURI = offset > 0 ? RecordingPlayback.resume(target.recording.playbackURI, elapsedSeconds: offset,
                                                                clock: clock) : target.recording.playbackURI
        guard let playbackURI else {
            status = "This recorder cannot seek within that segment."
            return
        }
        guard let camera = selectedCamera, let recorder = recorder(for: camera),
              let password = passwords[recorder.id],
              let url = CameraURLs.authenticated(playbackURI, expectedHost: recorder.host,
                                                  username: recorder.username, password: password, port: recorder.rtspPort) else {
            status = "The recorder returned a playback address for a different host."
            return
        }
        let requestID = UUID()
        playbackID = requestID
        playbackStreamNote = nil
        playbackPlayer.onPlaybackTime = { [weak self] seconds in
            guard let self else { return }
            self.selectedTime = min(target.time.addingTimeInterval(seconds), target.recording.end)
            if self.status == "Opening recording…" || self.status == "Buffering recording…" {
                self.status = "Playing recording…"
            }
        }
        playbackPlayer.onRecovery = { [weak self] attempt in
            guard let self, self.playbackID == requestID else { return }
            self.status = "Connection interrupted. Resuming recording (attempt \(attempt))…"
            if attempt == 1 {
                Task { await self.findRecordedSubstream(recorder: recorder, camera: camera, password: password,
                                                        target: target, requestID: requestID) }
            }
        }
        playbackPlayer.onStreamQuality = { [weak self] quality in
            guard let self, self.playbackID == requestID else { return }
            self.status = quality == .sub ? "Using lower-bandwidth recorded substream." : "Substream unavailable. Resuming main recording."
            self.playbackStreamNote = quality == .sub ? "Using recorded substream" : "Recorded substream failed; using main"
        }
        playbackPlayer.onResumed = { [weak self] in
            self?.status = "Playback resumed."
        }
        playbackPlayer.onBuffering = { [weak self] in
            guard let self, self.playbackID == requestID else { return }
            self.status = "Buffering recording…"
        }
        playbackPlayer.onCompleted = { [weak self] in
            guard let self else { return }
            self.selectedTime = min(target.recording.end, self.timelineEnd.addingTimeInterval(-1))
            if let next = RecordingTimeline.next(after: target.recording, recordings: self.recordings), next.time < self.timelineEnd {
                self.play(at: next.time)
            } else { self.status = "End of recordings for this range." }
        }
        playbackPlayer.onFailure = { [weak self] in
            self?.status = "The recorder could not resume this segment. Select another time to retry."
        }
        status = playbackPlayer.play(url, recoverRecording: true, clock: clock) ? "Opening recording…" : "Could not start playback."
    }

    private func findRecordedSubstream(recorder: Recorder, camera: Camera, password: String,
                                       target: (recording: Recording, time: Date), requestID: UUID) async {
        let matches: [Recording]
        do { matches = try await ISAPIClient.search(recorder: recorder, camera: camera, password: password,
                                                   on: target.time, quality: .sub, clock: recordingClock) }
        catch {
            if playbackID == requestID { playbackStreamNote = "Could not check recorded substream" }
            return
        }
        guard playbackID == requestID else { return }
        guard let match = matches.first(where: { $0.start <= target.time && $0.end > target.time.addingTimeInterval(5)
            && $0.playbackURI.lastPathComponent == String(camera.channelNumber * 100 + StreamQuality.sub.rawValue) }) else {
            playbackStreamNote = "No recorded substream at this time"
            return
        }
        let offset = target.time.timeIntervalSince(match.start)
        let uri = offset > 0 ? RecordingPlayback.resume(match.playbackURI, elapsedSeconds: offset,
                                                       clock: recordingClock) : match.playbackURI
        guard let uri, let authenticated = CameraURLs.authenticated(uri, expectedHost: recorder.host,
                                                                     username: recorder.username, password: password,
                                                                     port: recorder.rtspPort) else { return }
        playbackPlayer.setRecordedSubstream(authenticated)
        playbackStreamNote = "Recorded substream available"
    }

    func togglePlayback() {
        if playbackPlayer.isActive {
            playbackPlayer.togglePause()
            status = playbackPlayer.isPaused ? "Playback paused." : "Playing recording…"
        } else { play(at: selectedTime) }
    }

    func stopPlayback() {
        playbackID = UUID()
        playbackStreamNote = nil
        playbackPlayer.stop()
        status = "Playback stopped."
    }

    func download(_ parts: [RecordingDownloadPart], camera: Camera, to url: URL) throws {
        guard downloadTask == nil, let recorder = recorder(for: camera),
              let password = passwords[recorder.id] else { throw RecordingExportError.connectFirst }
        let destination = try RecordingExportDestination(url: url)
        let streams = try parts.map { part in
            guard let stream = CameraURLs.authenticated(part.playbackURI, expectedHost: recorder.host,
                                                        username: recorder.username, password: password, port: recorder.rtspPort) else {
                throw RecordingExportError.unexpectedSource
            }
            return RecordingDownloadPart(start: part.start, end: part.end, playbackURI: stream)
        }
        downloadProgress = .starting
        downloadTask = Task { [weak self] in
            defer {
                self?.downloadProgress = nil
                self?.downloadTask = nil
            }
            do {
                try await RecordingExporter.save(streams, to: destination) { [weak self] progress in
                    self?.downloadProgress = progress
                }
                self?.downloadNotice = RecordingDownloadNotice(title: "Recording Saved", detail: url.lastPathComponent)
            } catch is CancellationError {
                return
            } catch {
                self?.downloadNotice = RecordingDownloadNotice(title: "Download Failed", detail: error.localizedDescription)
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }
}

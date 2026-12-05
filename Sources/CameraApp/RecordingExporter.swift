import AVFoundation
import Foundation

enum RecordingExportError: LocalizedError {
    case connectFirst, unexpectedSource, vlcUnavailable, streamFailed, stalled
    case invalidVideo, incomplete, cannotCombine, destinationChanged

    var errorDescription: String? {
        switch self {
        case .connectFirst: return "Connect to the recorder and search for recordings first."
        case .unexpectedSource: return "The recorder returned a download address for a different host."
        case .vlcUnavailable: return "Install VLC in Applications to download recordings."
        case .streamFailed: return "The recorder could not stream this clip."
        case .stalled: return "The recorder stopped sending video. Try downloading again."
        case .invalidVideo: return "The recording could not be converted to a playable MP4."
        case .incomplete: return "The recorder returned less video than requested. Try a shorter range."
        case .cannotCombine: return "The recording segments could not be combined. Try downloading them separately."
        case .destinationChanged: return "A file at the chosen location changed during the download. Choose another location."
        }
    }
}

struct RecordingExportDestination: Sendable {
    let url: URL
    private let original: FileStamp?

    private struct FileStamp: Equatable, Sendable {
        let inode: UInt64?
        let fileSize: UInt64?
        let modified: Date?
    }

    init(url: URL) throws {
        self.url = url
        original = try Self.stamp(at: url)
    }

    func install(_ source: URL) throws {
        let files = FileManager.default
        let staged = url.deletingLastPathComponent()
            .appendingPathComponent(".Hikvision-Download-\(UUID().uuidString).mp4")
        defer { try? files.removeItem(at: staged) }
        try files.copyItem(at: source, to: staged)
        try Task.checkCancellation()
        guard try Self.stamp(at: url) == original else { throw RecordingExportError.destinationChanged }
        if original == nil {
            try files.moveItem(at: staged, to: url)
        } else {
            _ = try files.replaceItemAt(url, withItemAt: staged)
        }
    }

    private static func stamp(at url: URL) throws -> FileStamp? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw RecordingExportError.destinationChanged
        }
        return FileStamp(inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                         fileSize: (attributes[.size] as? NSNumber)?.uint64Value,
                         modified: attributes[.modificationDate] as? Date)
    }
}

struct RecordingDownloadProgress: Sendable {
    let fraction: Double
    let bytesPerSecond: Double?

    static let starting = Self(fraction: 0, bytesPerSecond: 0)
    static let saving = Self(fraction: 1, bytesPerSecond: nil)
}

enum RecordingExporter {
    private struct Clip {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let range: CMTimeRange
        let needsTrim: Bool
    }

    static func save(_ parts: [RecordingDownloadPart], to destination: RecordingExportDestination,
                     progress: @MainActor (RecordingDownloadProgress) -> Void) async throws {
        let total = parts.reduce(0) { $0 + $1.duration }
        guard total > 0 else { throw RecordingDownload.PlanError.noFootage }
        guard let instance = VLCEnvironment.makeExportInstance() else { throw RecordingExportError.vlcUnavailable }
        defer { libvlc_release(instance) }

        // Only a generated path reaches VLC's stream output options.
        let directory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("Hikvision-Download-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        var clips: [Clip] = []
        var completed: TimeInterval = 0
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let local = directory.appendingPathComponent("part-\(index).mp4")
            let offset = completed
            try await transcode(part, to: local, using: instance) { elapsed, bytesPerSecond in
                await progress(RecordingDownloadProgress(fraction: min(0.99, (offset + elapsed) / total),
                                                         bytesPerSecond: bytesPerSecond))
            }
            clips.append(try await validate(local, expected: part.duration))
            completed += part.duration
        }

        try Task.checkCancellation()
        await progress(.saving)
        let output: URL
        if clips.count == 1, let only = clips.first, !only.needsTrim {
            output = only.asset.url
        } else {
            output = directory.appendingPathComponent("recording.mp4")
            try await combine(clips, to: output)
            _ = try await validate(output, expected: clips.reduce(0) { $0 + $1.range.duration.seconds })
        }
        try Task.checkCancellation()
        try destination.install(output)
    }

    private static func transcode(_ part: RecordingDownloadPart, to output: URL, using instance: OpaquePointer,
                                  progress: (TimeInterval, Double) async -> Void) async throws {
        guard let media = libvlc_media_new_location(instance, part.playbackURI.absoluteString) else {
            throw RecordingExportError.streamFailed
        }
        defer { libvlc_media_release(media) }

        let videoClock = RecordingVideoClock()
        let clockContext = Unmanaged.passRetained(videoClock)
        libvlc_log_set(instance, RecordingVideoClock.log, clockContext.toOpaque())
        defer {
            libvlc_log_unset(instance)
            clockContext.release()
        }

        let timing = VLCEnvironment.hasStreamOutputStats ? "stats{prefix=download}:" : ""
        // Use an MP4 time scale that preserves closely spaced opening samples from RTSP.
        let chain = "#\(timing)transcode{vcodec=h264,venc=x264{preset=veryfast,bframes=0},fps=30000/1001,acodec=mp4a,ab=128,samplerate=44100}" +
                    ":std{access=file,mux=mp4,dst=\(output.path)}"
        libvlc_media_add_option_flag(media, ":sout=\(chain)", UInt32(libvlc_media_option_trusted))
        libvlc_media_add_option(media, ":rtsp-tcp")
        libvlc_media_add_option(media, ":network-caching=1000")
        libvlc_media_add_option(media, ":stop-time=\(part.duration)")
        libvlc_media_add_option(media, ":no-sout-spu")
        guard let player = libvlc_media_player_new_from_media(media) else { throw RecordingExportError.streamFailed }
        defer { libvlc_media_player_release(player) }
        guard libvlc_media_player_play(player) == 0 else { throw RecordingExportError.streamFailed }
        defer { libvlc_media_player_stop(player) }

        var lastReadBytes: UInt32 = 0
        var lastFileSize: UInt64 = 0
        var lastActivity = ProcessInfo.processInfo.systemUptime
        var meter = RecordingDownloadMeter(duration: part.duration, now: lastActivity)
        while true {
            try Task.checkCancellation()
            let state = libvlc_media_player_get_state(player)
            if state == libvlc_Ended || (state == libvlc_Stopped && lastFileSize > 0) { return }
            if state == libvlc_Error { throw RecordingExportError.streamFailed }
            var stats = libvlc_media_stats_t()
            let hasStats = libvlc_media_get_stats(media, &stats) != 0
            let receivedBytes = hasStats ? UInt32(bitPattern: stats.i_demux_read_bytes) : lastReadBytes
            let attributes = try? FileManager.default.attributesOfItem(atPath: output.path)
            let fileSize = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            let now = ProcessInfo.processInfo.systemUptime
            if receivedBytes != lastReadBytes || fileSize != lastFileSize {
                lastReadBytes = receivedBytes
                lastFileSize = fileSize
                lastActivity = now
            }
            if now - lastActivity > 30 { throw RecordingExportError.stalled }
            let playerTime = Double(libvlc_media_player_get_time(player)) / 1000
            meter.observe(now: now, playerTime: playerTime, videoTime: videoClock.elapsed, receivedBytes: receivedBytes)
            await progress(meter.elapsed, meter.bytesPerSecond)
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private static func validate(_ url: URL, expected: TimeInterval) async throws -> Clip {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              try await asset.load(.isPlayable),
              try await video.load(.formatDescriptions).contains(where: {
                  CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264
              }) else { throw RecordingExportError.invalidVideo }
        let sourceRange = try await video.load(.timeRange)
        let length = sourceRange.duration.seconds
        guard length.isFinite, length > 0 else { throw RecordingExportError.invalidVideo }
        guard length >= expected - min(2, expected * 0.2) else { throw RecordingExportError.incomplete }
        let needsTrim = length > expected + 0.1
        let retained = needsTrim ? CMTime(seconds: expected, preferredTimescale: 600) : sourceRange.duration
        return Clip(asset: asset, video: video, range: CMTimeRange(start: sourceRange.start, duration: retained), needsTrim: needsTrim)
    }

    private static func combine(_ clips: [Clip], to url: URL) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RecordingExportError.cannotCombine
        }
        var audio: AVMutableCompositionTrack?
        var position = CMTime.zero
        for clip in clips {
            try Task.checkCancellation()
            try video.insertTimeRange(clip.range, of: clip.video, at: position)
            if let source = try await clip.asset.loadTracks(withMediaType: .audio).first {
                let available = try await source.load(.timeRange)
                let overlap = CMTimeRangeGetIntersection(clip.range, otherRange: available)
                if overlap.isValid && !overlap.isEmpty {
                    if audio == nil {
                        audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    }
                    guard let audio else { throw RecordingExportError.cannotCombine }
                    let audioStart = CMTimeAdd(position, CMTimeSubtract(overlap.start, clip.range.start))
                    try audio.insertTimeRange(overlap, of: source, at: audioStart)
                }
            }
            position = CMTimeAdd(position, clip.range.duration)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw RecordingExportError.cannotCombine
        }
        export.outputURL = url
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await withTaskCancellationHandler {
            await export.export()
        } onCancel: {
            export.cancelExport()
        }
        try Task.checkCancellation()
        guard export.status == .completed else { throw RecordingExportError.cannotCombine }
    }
}

// RTSP streams can send video without reporting a usable player time.
private final class RecordingVideoClock {
    private let lock = NSLock()
    private var videoTrack: Int?
    private var duration: TimeInterval = 0

    var elapsed: TimeInterval { lock.withLock { duration } }

    static let log: libvlc_log_cb = { context, _, _, format, arguments in
        // Format only the stats module's packet message. Other VLC logs can contain stream URLs.
        guard let context, let format, let arguments,
              String(cString: format).hasPrefix("%s: track:%d type:%s segment_number:") else { return }
        var buffer = [CChar](repeating: 0, count: 192)
        let capacity = buffer.count
        let count = vsnprintf(&buffer, capacity, format, arguments)
        guard count > 0, count < capacity else { return }
        let clock = Unmanaged<RecordingVideoClock>.fromOpaque(context).takeUnretainedValue()
        clock.observe(String(cString: buffer))
    }

    private func observe(_ message: String) {
        let fields = message.split(separator: " ")
        guard fields.count == 7, fields[0] == "download:", fields[2] == "type:Video",
              let track = Int(fields[1].dropFirst("track:".count)),
              let delta = Int64(fields[4].dropFirst("dts_difference:".count)),
              let length = Int64(fields[5].dropFirst("length:".count)) else { return }
        let ticks = length > 0 ? length : delta
        guard ticks > 0 else { return }
        lock.withLock {
            guard videoTrack == nil || videoTrack == track else { return }
            videoTrack = track
            duration += Double(ticks) / 1_000_000
        }
    }
}

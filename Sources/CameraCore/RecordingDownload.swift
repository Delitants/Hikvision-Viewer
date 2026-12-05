import Foundation

public struct RecordingDownloadPart: Equatable {
    public let start: Date
    public let end: Date
    public let playbackURI: URL
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

public enum RecordingDownload {
    public enum PlanError: LocalizedError {
        case invalidRange, noFootage, cannotTrim

        public var errorDescription: String? {
            switch self {
            case .invalidRange: return "Choose a recording range of at least one second."
            case .noFootage: return "There is no recorded video in this range."
            case .cannotTrim: return "This recorder only supports downloading this segment in full."
            }
        }
    }

    public static func plan(start: Date, end: Date, recordings: [Recording],
                            clock: RecordingClock) throws -> [RecordingDownloadPart] {
        let lower = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.up))
        let upper = Date(timeIntervalSince1970: end.timeIntervalSince1970.rounded(.down))
        guard lower < upper else { throw PlanError.invalidRange }

        let ordered = recordings.sorted {
            $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start
        }
        var parts: [RecordingDownloadPart] = []
        var cursor = lower
        for recording in ordered {
            if recording.start >= upper { break }
            let from = max(cursor, recording.start)
            let through = min(upper, recording.end)
            guard from < through else { continue }
            let url = try boundedURL(recording, from: from, through: through, clock: clock)
            parts.append(RecordingDownloadPart(start: from, end: through, playbackURI: url))
            cursor = through
        }
        guard !parts.isEmpty else { throw PlanError.noFootage }
        return parts
    }

    private static func boundedURL(_ recording: Recording, from: Date, through: Date,
                                   clock: RecordingClock) throws -> URL {
        if from == recording.start && through == recording.end { return recording.playbackURI }
        guard var components = URLComponents(url: recording.playbackURI, resolvingAgainstBaseURL: false),
              var items = components.queryItems,
              let startIndex = items.firstIndex(where: { $0.name.lowercased() == "starttime" }),
              let endIndex = items.firstIndex(where: { $0.name.lowercased() == "endtime" }),
              let startValue = items[startIndex].value, clock.parsePlaybackString(startValue) != nil,
              let endValue = items[endIndex].value, clock.parsePlaybackString(endValue) != nil else {
            throw PlanError.cannotTrim
        }
        items[startIndex].value = clock.playbackString(from: from)
        items[endIndex].value = clock.playbackString(from: through)
        components.queryItems = items
        guard let url = components.url else { throw PlanError.cannotTrim }
        return url
    }
}

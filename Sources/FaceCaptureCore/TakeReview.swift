import Foundation
import CompanionFormat

/// A stopped take prepared for read-only review. Keep only the signals the phone
/// displays, not every frame's 103 floats, transforms or decoded audio samples.
public struct TakeReview: Sendable {
    public struct Sample: Sendable {
        public let time: Double
        public let jaw, blink, funnel: Float
        public let tracked, cameraNormal: Bool
        public var reliable: Bool { tracked && cameraNormal }
    }

    public struct TrackingGap: Sendable, Equatable {
        public let start, end: Double
        public var midpoint: Double { start + (end - start) / 2 }
    }

    /// A peak envelope keeps short blinks visible on a narrow phone display.
    public struct Bin: Sendable {
        public private(set) var jaw: Float = 0
        public private(set) var blink: Float = 0
        public private(set) var funnel: Float = 0
        public private(set) var warning = false

        fileprivate mutating func add(_ sample: Sample) {
            jaw = max(jaw, sample.jaw)
            blink = max(blink, sample.blink)
            funnel = max(funnel, sample.funnel)
            warning = warning || !sample.reliable
        }
    }

    public let samples: [Sample]
    public let envelope: [Bin]
    public let unreliableStarts: [Int]
    public let reliableCount: Int
    /// A clock stall can leave a gap even when every recorded frame is reliable.
    public let trackingGaps: [TrackingGap]
    public let neutralEnd: Double
    public let duration: Double
    public let words: [WordTiming]
    /// Start of the device-rate audio relative to the first frame. May be negative.
    public let audioOffset: Double?
    public let audio: Data?

    /// Find the last recorded frame at or before the playhead, including irregular
    /// intervals caused by dropped sensor frames. Never interpolate across gaps.
    public func frameIndex(at time: Double) -> Int {
        var low = 0, high = samples.count
        while low < high {
            let mid = low + (high - low) / 2
            if samples[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    private func firstGapStartingAtOrAfter(_ time: Double) -> Int {
        var low = 0, high = trackingGaps.count
        while low < high {
            let mid = low + (high - low) / 2
            if trackingGaps[mid].start < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// A tracked pose bounding a gap remains valid at its own timestamp.
    public func gap(at time: Double) -> TrackingGap? {
        guard time >= 0, time <= duration else { return nil }
        if time == 0, !samples[0].tracked, trackingGaps.first?.start == 0 { return trackingGaps.first }
        let i = firstGapStartingAtOrAfter(time)
        guard i > 0 else { return nil }
        let gap = trackingGaps[i - 1]
        if time == duration, !samples[samples.count - 1].tracked, gap.end == duration { return gap }
        return time < gap.end ? gap : nil
    }

    /// Wrap around after the last gap. Seek to the midpoint to inspect the
    /// missing interval even when there is no recorded sample inside it.
    public func nextGap(after time: Double) -> TrackingGap? {
        let i = firstGapStartingAtOrAfter(time)
        return i < trackingGaps.count ? trackingGaps[i] : trackingGaps.first
    }

    public func word(at time: Double) -> String? {
        var low = 0, high = words.count
        while low < high {
            let mid = low + (high - low) / 2
            if words[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time < words[low - 1].end else { return nil }
        return words[low - 1].word
    }

    /// Negative values indicate how long to wait before starting the player.
    public func audioPosition(at time: Double) -> Double? { audioOffset.map { time - $0 } }

    init(folder: URL, manifest: CaptureManifest) throws {
        let studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        let names = FaceFrame.blendShapeNames
        guard studio.blendShapeNames == names,
              let jaw = names.firstIndex(of: "jawOpen"), let funnel = names.firstIndex(of: "mouthFunnel"),
              let left = names.firstIndex(of: "eyeBlinkLeft"), let right = names.firstIndex(of: "eyeBlinkRight") else {
            throw CaptureError("The recording uses an unknown blend shape order.")
        }
        let data = try Data(contentsOf: folder.appendingPathComponent(FaceCapture.framesFile), options: .alwaysMapped)
        var first: Double?, last = 0.0
        var rows = [Sample](), starts = [Int](), reliable = 0
        try FaceFrameFile.visit(data) { frame in
            if first == nil { first = frame.timestamp }
            last = frame.timestamp
            let v = frame.values
            let sample = Sample(time: frame.timestamp - (first ?? frame.timestamp), jaw: v[jaw],
                                blink: max(v[left], v[right]), funnel: v[funnel],
                                tracked: frame.isTracked, cameraNormal: frame.isCameraNormal)
            if sample.reliable { reliable += 1 }
            else if rows.last?.reliable != false { starts.append(rows.count) }
            rows.append(sample)
        }
        try Task.checkCancellation()
        guard let first, let span = rows.last?.time, span.isFinite,
              rows.count == studio.frameCount, abs(studio.durationSeconds - span) <= 0.001,
              studio.neutral.start >= 0, studio.neutral.end >= studio.neutral.start else {
            throw CaptureError("The recorded frames do not match the take’s duration or frame count.")
        }
        duration = span
        neutralEnd = min(span, studio.neutral.end)
        samples = rows
        reliableCount = reliable
        unreliableStarts = starts
        let clock = FaceTrackingClock(first: first, last: last)
        var gaps = [TrackingGap]()
        clock.visitGaps(in: rows.lazy.filter(\.tracked).map(\.time)) { start, end in
            gaps.append(TrackingGap(start: start, end: end))
        }
        trackingGaps = gaps
        var bins = [Bin](repeating: Bin(), count: min(rows.count, 360))
        for row in rows {
            let i = span == 0 ? 0 : min(bins.count - 1, Int(row.time / span * Double(bins.count)))
            bins[i].add(row)
        }
        envelope = bins
        if let info = studio.audio {
            let offset = info.firstSampleTime - first
            guard offset.isFinite, info.channels == 1, info.sampleRate > 0 else {
                throw CaptureError("The recording has an invalid audio clock.")
            }
            audioOffset = offset
            audio = try Data(contentsOf: folder.appendingPathComponent(FaceCapture.audioFile), options: .alwaysMapped)
        } else {
            audioOffset = nil
            audio = nil
        }
        if manifest.files.contains(where: { $0.path == FaceCapture.wordsFile }) {
            let url = folder.appendingPathComponent(FaceCapture.wordsFile)
            words = try JSONDecoder().decode([WordTiming].self, from: Data(contentsOf: url, options: .mappedIfSafe))
            var previous = 0.0
            for word in words {
                guard word.start >= previous, word.end >= word.start, (0...1).contains(word.confidence) else {
                    throw CaptureError("Word timings are out of order or have invalid confidence.")
                }
                previous = word.start
            }
        } else { words = [] }
    }
}

import Foundation

/// Provenance of one converted 60 Hz pose. A bridge between two nearby
/// tracked samples is distinct from holding one pose across a tracking loss.
enum CaptureSampling: Sendable { case source, interpolated, held }

public struct CaptureSpan: Encodable, Equatable, Identifiable, Sendable {
    public let first, last: Int
    public var id: Int { first }
    public var count: Int { last - first + 1 }
    public var frames: ClosedRange<Int> { first...last }
}

public struct CaptureRangeReport: Encodable, Equatable, Sendable {
    public let recordedFrames, fullOutputFrames: Int
    public let first, last, frameCount: Int
    public let sourceStartSeconds, sourceEndSeconds: Double
    public let durationMicroseconds: Int
    public let directSamples, interpolatedSamples, heldSamples: Int
}

/// The full-take map is immutable. Prefix counts keep moving the in/out
/// points constant-time even for a ten-minute capture with thousands of gaps.
public struct CaptureCoverage: Sendable {
    public let held: [CaptureSpan]
    public let uninterrupted: [CaptureSpan]
    public let longest: CaptureSpan?
    private let heldThrough, interpolatedThrough: [Int]

    init(_ samples: [CaptureSampling]) {
        var held: [CaptureSpan] = [], uninterrupted: [CaptureSpan] = []
        var heldCounts = [0], interpolatedCounts = [0]
        var start = 0, best: CaptureSpan?
        for (i,sample) in samples.enumerated() {
            heldCounts.append(heldCounts[i] + (sample == .held ? 1 : 0))
            interpolatedCounts.append(interpolatedCounts[i] + (sample == .interpolated ? 1 : 0))
            if i+1 < samples.count, (samples[i+1] == .held) == (sample == .held) { continue }
            let span = CaptureSpan(first:start,last:i)
            if sample == .held { held.append(span) }
            else if span.count >= 2 {
                uninterrupted.append(span)
                if span.count > (best?.count ?? 0) { best = span }
            }
            start = i+1
        }
        self.held = held
        self.uninterrupted = uninterrupted
        longest = best
        heldThrough = heldCounts
        interpolatedThrough = interpolatedCounts
    }

    fileprivate func counts(from first: Int, through last: Int) -> (held:Int, interpolated:Int) {
        (heldThrough[last+1] - heldThrough[first], interpolatedThrough[last+1] - interpolatedThrough[first])
    }
}

/// An animation excerpt contains only channel samples and timing. The
/// source recording, words, prompt, device and identifiers stay in the take.
public struct CaptureExcerpt: Sendable {
    public let report: CaptureRangeReport
    let track: Track
    let sourceBundle: URL?

    public func write(to url: URL, rig: FaceRig? = nil, fitLips: Bool) throws {
        try write(to:url,rig:rig,fit:S11Fit(lips:fitLips))
    }

    public func write(to url: URL, rig: FaceRig? = nil, fit: S11Fit = .source) throws {
        try CaptureImport.checkDestination(url,source:sourceBundle)
        if let rig { try rig.export(track,to:url,fit:fit) }
        else if fit != .source { throw StudioError("Use the bundled S11.glb to fit lips or blinks.") }
        else { try track.write(url,options:.withoutOverwriting) }
    }
}

public extension ImportedCapture {
    var fullRange: ClosedRange<Int> { 0...(frameCount-1) }
    var frameClock: FaceFrameClock { FaceFrameClock(durationMicroseconds:track.durationMicroseconds) }

    /// Use the real last timestamp: the final sample can be less than one
    /// nominal interval from its predecessor.
    func nearestFrame(to seconds: Double) -> Int {
        frameClock.nearestFrame(to:seconds)
    }

    func seconds(at frame:Int) -> Double { frameClock.seconds(at:frame) }

    /// Enclose every chosen word, including overlaps. A transcript may
    /// extend beyond the recording. Never silently truncate that selection.
    func wordRange(from first: Int, through last: Int) throws -> ClosedRange<Int> {
        guard first <= last, words.indices.contains(first), words.indices.contains(last) else {
            throw StudioError("Select ordered word indices from the take. The first word is zero.")
        }
        let start = words[first].start
        let end = words[first...last].reduce(start) { max($0,$1.end) }
        guard start.isFinite, end.isFinite, start >= 0, start < end,
              start < duration, end <= duration + 0.0000005 else {
            throw StudioError("Select words with nonzero duration inside the recorded frame span.")
        }
        var low = nearestFrame(to:start), high = nearestFrame(to:end)
        if track.time(low) > start { low -= 1 }
        if track.time(high) < end, high < frameCount-1 { high += 1 }
        return low...high
    }

    func rangeReport(_ range: ClosedRange<Int>) throws -> CaptureRangeReport {
        let first = range.lowerBound, last = range.upperBound
        guard first >= 0, first < last, last < frameCount else {
            throw StudioError("Choose at least two consecutive output frames in 0…\(frameCount-1).")
        }
        let counts = coverage.counts(from:first,through:last)
        let count = last-first+1
        let start = track.time(first), end = track.time(last)
        // FTRK stores integer microseconds and demands 1 + ceil(60 * t)
        // frames. Rounding one 60 Hz step to 16,667 µs would invent a third
        // sample. Constrain the rounded duration to the valid integer window.
        let shortest = (count-2)*1_000_000/60 + 1
        let longest = (count-1)*1_000_000/60
        let micros = min(longest,max(shortest,Int(((end-start)*1_000_000).rounded())))
        return CaptureRangeReport(recordedFrames:report.capturedFrames,fullOutputFrames:frameCount,
            first:first,last:last,frameCount:count,
            sourceStartSeconds:start,sourceEndSeconds:end,durationMicroseconds:micros,
            directSamples:count-counts.held-counts.interpolated,
            interpolatedSamples:counts.interpolated,heldSamples:counts.held)
    }

    func excerpt(_ range: ClosedRange<Int>, rejectHolds: Bool = false) throws -> CaptureExcerpt {
        let selected = try rangeReport(range)
        guard !rejectHolds || selected.heldSamples == 0 else {
            throw StudioError("This selection includes \(selected.heldSamples) held samples. Choose an uninterrupted range.")
        }
        if range == fullRange { return CaptureExcerpt(report:selected,track:track,sourceBundle:sourceBundle) }
        let cropped = Track(captured:Array(track.frames[range]),durationMicroseconds:selected.durationMicroseconds,
                            emotion:track.emotion)
        return CaptureExcerpt(report:selected,track:cropped,sourceBundle:sourceBundle)
    }
}

extension CaptureCommand {
    private struct Ranges: Encodable {
        let framesPerSecond: Int
        let wordCount: Int
        let selected: CaptureRangeReport
        let held, uninterrupted: [CaptureSpan]
        let longest: CaptureSpan?
    }

    static func range(_ spec: String?, in take: ImportedCapture) throws -> ClosedRange<Int> {
        guard let spec else { return take.fullRange }
        if spec == "longest" {
            guard let run = take.coverage.longest else {
                throw StudioError("This take has no uninterrupted run of at least two output frames.")
            }
            return run.frames
        }
        let values = spec.split(separator:":",omittingEmptySubsequences:false)
        if values.count == 3, values[0] == "words", let first = Int(values[1]), let last = Int(values[2]) {
            return try take.wordRange(from:first,through:last)
        }
        guard values.count == 2, let start = Int(values[0]), let end = Int(values[1]),
              start >= 0, start < end, end < take.frameCount else {
            throw StudioError("Use --range longest, words:FIRST:LAST or FIRST:LAST with two frames in 0…\(take.frameCount-1).")
        }
        return start...end
    }

    static func ranges(_ take: ImportedCapture, spec: String?) throws -> String {
        let selected = try take.rangeReport(range(spec,in:take))
        let report = Ranges(framesPerSecond:60,wordCount:take.words.count,selected:selected,held:take.coverage.held,
                            uninterrupted:take.coverage.uninterrupted,longest:take.coverage.longest)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        return String(decoding:try encoder.encode(report),as:UTF8.self)
    }
}

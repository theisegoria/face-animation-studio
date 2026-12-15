import Foundation

/// Timing review on fixed 60 Hz source samples. Every offset is scored on
/// exactly the same tracked poses. The reference and project stay unchanged.
public enum CaptureAlignment {
    /// One validated, immutable comparison track. Reuse its decoded frames
    /// through range changes without retaining a sandbox file grant.
    public struct ReferenceTrack: Sendable {
        private let track: Track

        public init(contentsOf url: URL) throws {
            guard url.isFileURL else { throw StudioError("Choose a local face track.") }
            let data = try Data(contentsOf:url)
            if url.pathExtension.lowercased() == "json" {
                track = try JSONDecoder().decode(Track.self,from:data)
                _ = try track.encoded()
            } else {
                track = try Track(data)
            }
        }

        public func review(_ take: ImportedCapture, frames: ClosedRange<Int>) throws -> Report {
            try CaptureAlignment.review(take,bake:track,frames:frames)
        }
    }

    public enum Outcome: String, Encodable, Sendable {
        case resolved, insufficientSupport, limitedMotion, ambiguous, atLimit
        public var message: String {
            switch self {
            case .resolved: "The search found a distinct timing match."
            case .insufficientSupport: "Use at least 31 eligible samples spanning half a second."
            case .limitedMotion: "One track has too little jaw and mouth movement to estimate timing."
            case .ambiguous: "Multiple offsets fit nearly equally well. Try a different phrase."
            case .atLimit: "The best match is at the search limit. Check the time origin."
            }
        }
    }

    public struct Score: Encodable, Sendable, Identifiable {
        public let quarterFrames: Int
        public let offsetMS, rms: Double
        public var id: Int { quarterFrames }
    }

    public struct Channel: Encodable, Sendable, Identifiable {
        public let name: String
        public let originalRMS: Double
        public let alignedRMS: Double?
        public var id: String { name }
    }

    public struct Word: Encodable, Sendable, Identifiable {
        public let index, frames, used: Int
        public let startSeconds, endSeconds: Double
        public let originalRMS, alignedRMS: Double?
        public var id: Int { index }
    }

    public struct Report: Encodable, Sendable {
        public let format = "face.capture-alignment.v1"
        public let selection: CaptureRangeReport
        public let bakeDuration: Double
        public let usableFrames, interpolatedFrames, excludedEdges: Int
        public let outcome: Outcome
        public let originalRMS, alignedRMS, offsetMS: Double?
        public let scores: [Score]
        public let channels: [Channel]
        public let words: [Word]

        public var summary: String {
            var lines = ["Frames \(selection.first)–\(selection.last) · \(usableFrames) usable · \(interpolatedFrames) interpolated",
                         "Excluded · \(selection.heldSamples) held · \(excludedEdges) outside the fixed search window",
                         outcome.message]
            if let offsetMS, let alignedRMS, let originalRMS {
                lines.append(String(format:"Bake offset %+.2f ms · positive means late · jaw and mouth RMS %.6f → %.6f",
                                    offsetMS,originalRMS,alignedRMS))
            } else if let originalRMS {
                lines.append(String(format:"Jaw and mouth RMS at zero offset %.6f",originalRMS))
            }
            return lines.joined(separator:"\n")
        }

        public func json() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            return String(decoding:try encoder.encode(self),as:UTF8.self)
        }
    }

    public static func review(_ capture: ImportedCapture, with project: Project,
                              frames: ClosedRange<Int>) throws -> Report {
        try Task.checkCancellation()
        _ = try capture.rangeReport(frames)
        return try review(capture,bake:Track(Performer(project)),frames:frames)
    }

    private static let slots = CaptureCompare.jawMouthSlots
    private static let steps = Int((CaptureCompare.reach/CaptureCompare.step).rounded())

    static func review(_ capture: ImportedCapture, bake: Track,
                       frames: ClosedRange<Int>) throws -> Report {
        try Task.checkCancellation()
        let selection = try capture.rangeReport(frames)
        let duration = Double(bake.durationMicroseconds)/1e6
        let cap = capture.track
        var valid = [Int](), edges = 0, bridged = 0
        for index in frames {
            guard capture.report.sampling[index] != .held else { continue }
            // A valid sample must remain inside the bake over the whole search
            // interval. A poor match cannot win by sliding past a bad edge.
            let seconds = cap.time(index)
            guard seconds+1e-12 >= CaptureCompare.reach,
                  seconds+CaptureCompare.reach <= duration+1e-12 else {
                edges += 1
                continue
            }
            if capture.report.sampling[index] == .interpolated { bridged += 1 }
            valid.append(index)
        }
        let enough = valid.count >= 31 && cap.time(valid[valid.count-1])-cap.time(valid[0]) >= 0.5-1e-12
        let zero = try residuals(cap,bake,frames:valid,offset:0)
        var scores = [Score](), decision = Outcome.insufficientSupport
        var selected: Score?
        if enough {
            if zero.captureRange < 0.01 || zero.bakeRange < 0.01 {
                decision = .limitedMotion
            } else {
                for tick in -steps...steps {
                    try Task.checkCancellation()
                    let seconds = Double(tick)*CaptureCompare.step
                    let sum = tick == 0 ? zero.total : try error(cap,bake,frames:valid,offset:seconds)
                    let rms = sqrt(sum/Double(valid.count*slots.count))
                    scores.append(Score(quarterFrames:tick,offsetMS:seconds*1000,rms:rms))
                }
                let choice = best(scores)
                decision = choice.outcome
                selected = choice.match
            }
        }
        let aligned = try selected.map { try residuals(cap,bake,frames:valid,offset:$0.offsetMS/1000) }
        let count = Double(valid.count)
        let channels = valid.isEmpty ? [] : slots.indices.map { index in
            Channel(name:Track.names[slots[index]],originalRMS:sqrt(zero.channels[index]/count),
                    alignedRMS:aligned.map { sqrt($0.channels[index]/count) })
        }
        let words = try wordErrors(capture,frames:frames,used:valid,zero:zero,aligned:aligned)
        return Report(selection:selection,bakeDuration:duration,usableFrames:valid.count,
                      interpolatedFrames:bridged,excludedEdges:edges,outcome:decision,
                      originalRMS:valid.isEmpty ? nil : sqrt(zero.total/Double(valid.count*slots.count)),
                      alignedRMS:selected?.rms,offsetMS:selected?.offsetMS,
                      scores:scores,channels:channels,words:words)
    }

    private static func best(_ scores: [Score]) -> (outcome: Outcome, match: Score?) {
        guard let best = scores.min(by:{ ($0.rms,abs($0.quarterFrames),$0.quarterFrames) <
                                        ($1.rms,abs($1.quarterFrames),$1.quarterFrames) }) else {
            return (.insufficientSupport,nil)
        }
        // Quarter-frame neighbours around a single smooth minimum should not
        // count as separate matches. Check competitors at least 50 ms away.
        if scores.contains(where:{ abs($0.quarterFrames-best.quarterFrames) >= 12 &&
                                     $0.rms <= best.rms + max(0.0001,0.02*best.rms) }) {
            return (.ambiguous,nil)
        }
        guard abs(best.quarterFrames) < steps else { return (.atLimit,nil) }
        return (.resolved,best)
    }

    private struct Errors {
        var total = 0.0
        var captureRange = 0.0, bakeRange = 0.0
        var channels = Array(repeating:0.0,count:slots.count)
        var prefix = [0.0]
    }

    /// Track.time accounts for the last, possibly partial, 60 Hz interval.
    /// Indexing by seconds*60 alone would underweight its final sample.
    private static func interval(_ bake: Track, seconds: Double) -> (Int,Double) {
        let last = bake.frames.count-1
        let index = min(last-1,max(0,Int(seconds*60)))
        let firstTime = bake.time(index), length = bake.time(index+1)-firstTime
        let mix = (seconds-firstTime)/length
        if mix < 1e-10 { return (index,0) }
        if mix > 1-1e-10 { return (index,1) }
        return (index,mix)
    }

    private static func error(_ capture: Track, _ bake: Track, frames: [Int], offset: Double) throws -> Double {
        var total = 0.0
        for (count,i) in frames.enumerated() {
            if count.isMultiple(of:2048) { try Task.checkCancellation() }
            let (j,t) = interval(bake,seconds:capture.time(i)+offset)
            let source = capture.frames[i], left = bake.frames[j], right = bake.frames[j+1]
            for slot in slots {
                let a = Double(left[slot]), b = Double(right[slot])
                let diff = Double(source[slot])-(a+(b-a)*t)
                total += diff*diff
            }
        }
        return total
    }

    private static func residuals(_ capture: Track, _ bake: Track, frames: [Int], offset: Double) throws -> Errors {
        var result = Errors()
        var minA = Array(repeating:Double.infinity,count:slots.count)
        var minB = minA, maxA = Array(repeating:-Double.infinity,count:slots.count), maxB = maxA
        for (count,i) in frames.enumerated() {
            if count.isMultiple(of:2048) { try Task.checkCancellation() }
            let (j,t) = interval(bake,seconds:capture.time(i)+offset)
            let first = bake.frames[j], last = bake.frames[j+1], source = capture.frames[i]
            for (index,slot) in slots.enumerated() {
                let value = Double(source[slot]), left = Double(first[slot])
                let sampled = left+(Double(last[slot])-left)*t
                let square = (value-sampled)*(value-sampled)
                result.total += square
                result.channels[index] += square
                minA[index] = min(minA[index],value)
                maxA[index] = max(maxA[index],value)
                minB[index] = min(minB[index],sampled)
                maxB[index] = max(maxB[index],sampled)
            }
            result.prefix.append(result.total)
        }
        for i in slots.indices {
            result.captureRange = max(result.captureRange,maxA[i]-minA[i])
            result.bakeRange = max(result.bakeRange,maxB[i]-minB[i])
        }
        return result
    }

    /// Words keep their source indices. Prefix sums make overlapping spans
    /// cheap and ensure an untracked word never receives a made-up zero RMS.
    private static func wordErrors(_ take: ImportedCapture, frames: ClosedRange<Int>, used: [Int],
                                   zero: Errors, aligned: Errors?) throws -> [Word] {
        func lowerBound(_ time: Double, count: Int, frame: (Int) -> Int) -> Int {
            var low = 0, high = count
            while low < high {
                let mid = (low+high)/2
                if take.track.time(frame(mid)) < time { low = mid+1 } else { high = mid }
            }
            return low
        }
        var words = [Word]()
        for (index,word) in take.words.enumerated() {
            if index.isMultiple(of:256) { try Task.checkCancellation() }
            let start = lowerBound(word.start,count:frames.count) { frames.lowerBound+$0 }
            let end = lowerBound(word.end,count:frames.count) { frames.lowerBound+$0 }
            guard end > start else { continue }
            let first = lowerBound(word.start,count:used.count) { used[$0] }
            let last = lowerBound(word.end,count:used.count) { used[$0] }
            func rms(_ errors: Errors) -> Double? {
                guard last > first else { return nil }
                let sum = errors.prefix[last]-errors.prefix[first]
                return sqrt(max(0,sum)/Double((last-first)*slots.count))
            }
            words.append(Word(index:index,frames:end-start,used:last-first,startSeconds:word.start,
                              endSeconds:word.end,originalRMS:rms(zero),alignedRMS:aligned.flatMap(rms)))
        }
        return words
    }
}

import Foundation

extension StudioBench {
    static func measure(_ gate: String) throws -> ([BenchMetric],Int) {
        guard ["cpu"].contains(gate) else {
            throw StudioError("Available benchmark gates for this build: cpu.")
        }
        func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds-start)/1e6 }
        var rows = [BenchMetric]()

        let driver = try Performer(Project())
        let start = DispatchTime.now().uptimeNanoseconds
        let track = Track(driver)
        let ms = elapsed(start)
        rows.append(BenchMetric("face.sample.pose",ms*1000/Double(track.frames.count),"µs/pose"))
        rows.append(.bytes("face.sample.track",try track.encoded()))
        var peak: Float = 0
        for frame in track.frames {
            for value in frame.prefix(52) { peak = max(peak,abs(value)) }
        }
        rows.append(BenchMetric("face.sample.peakExpression",Double(peak),"weight",threshold:1))
        rows.append(BenchMetric("face.sample.blinks",Double(driver.blinks.count),"blinks"))

        // The same fixture in 50 ms chunks: equality with the bake, hold-back and append time.
        let stream = try FaceStream.profile(line:JSONEncoder().encode(driver.speech),chunk:0.05)
        rows.append(BenchMetric("face.stream.difference",Double(stream.largestDifference),"weight",threshold:0))
        rows.append(BenchMetric("face.stream.holdBack",stream.largestHoldBack*1000,"ms",
                                threshold:FaceStream.latencyBound*1000+0.000001))
        rows.append(BenchMetric("face.stream.append",stream.medianAppend*1_000_000,"µs/append"))
        return (rows,Int(driver.seed))
    }
}

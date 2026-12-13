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
        return (rows,Int(driver.seed))
    }
}

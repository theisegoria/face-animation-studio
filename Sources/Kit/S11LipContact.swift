import CryptoKit
import Foundation

/// A calibration of the shipped FaceNinja adaptation. The five pairs refer
/// to its original POSITION accessor, before normal and UV expansion.
/// Never assume that another mesh with the same filename or channels shares
/// these landmarks or that its closing shapes oppose the jaw in the same way.
struct S11LipContact: Sendable {
    private static let fingerprint = "de4318a108256ad6993a249f5da1e52e1e854dfd32607445036e6aaac46196c1"
    private static let pairs = [
        (upper:683, lower:1288, weight:1.0),
        (718,1320,2.0), (781,1368,4.0), (13010,13601,2.0), (12978,13569,1.0)
    ]

    private let rest: Double
    private let travel: [Double]

    init?(data: Data, base: [Point], samples: [[(Int,Point)]], slots: [Int]) {
        guard data.count == 43_995_512,
              SHA256.hash(data:data).map({ String(format:"%02x",$0) }).joined() == Self.fingerprint
        else { return nil }
        // A weighted vertical separation in millimetres, measured in the
        // face's own coordinates. Project all 52 deltas onto it just once.
        var coefficient = [Int:Double]()
        var neutral = 0.0
        for (upper,lower,weight) in Self.pairs {
            let scale = weight * 1000 / 10
            coefficient[upper] = scale
            coefficient[lower] = -scale
            neutral += (Double(base[upper].y) - Double(base[lower].y)) * scale
        }
        rest = neutral
        travel = slots.map { slot in
            var sum = 0.0
            for (index,delta) in samples[slot] {
                if let scale = coefficient[index] { sum += scale * Double(delta.y) }
            }
            return sum
        }
        guard travel[Shape.mouthClose.rawValue] < 0, travel[Shape.mouthShrugLower.rawValue] < 0 else { return nil }
    }

    func separation(_ row: [Float]) -> Double {
        var distance = rest
        for i in travel.indices { distance += Double(row[i]) * travel[i] }
        return distance
    }

    /// S-11's mouthClose cancels the travel of an open jaw. The speech
    /// driver already closes the jaw for M/B/P and F/V. Only release as much
    /// excess travel as needed, keeping natural compression on a seal and
    /// room for the rolled lower lip under the upper teeth on a fricative.
    func fit(_ row: [Float]) -> [Float] {
        let close = Shape.mouthClose.rawValue, shrug = Shape.mouthShrugLower.rawValue
        guard row[close] > 0 else { return row }
        let minimum = -0.38 + 1.25 * Double(row[Shape.mouthRollLower.rawValue])
        var excess = minimum - separation(row)
        guard excess > 0 else { return row }
        var output = row
        for i in [close,shrug] where excess > 0 {
            // Fade any secondary change with the incoming closure. An
            // isolated shrug, or a tiny trace of close, stays intact.
            let available = Double(row[i]) * (i == shrug ? Double(row[close]) : 1)
            let release = min(available,excess / -travel[i])
            output[i] = Float(Double(row[i]) - release)
            excess += release * travel[i]
        }
        return output
    }

    /// Fit the keys before interpolation, just like the exported glTF
    /// LINEAR sampler. A final partial interval ends at the exact take time.
    func sample(seconds: Double, duration: Double, fitLips: Bool, frame: (Int) -> [Float]) -> [Float] {
        func key(_ index: Int) -> [Float] {
            let row = frame(index)
            return fitLips ? fit(row) : row
        }
        let t = min(duration,max(0,seconds))
        // The normalized scrub position can put 0.25 s just below a
        // phoneme boundary. Use the same exact key in both comparison modes.
        let nearest = (t * 60).rounded()
        if abs(t * 60 - nearest) < 1e-9 { return key(Int(nearest)) }
        let index = Int(t * 60)
        let start = Double(index) / 60, end = min(duration,Double(index+1) / 60)
        var result = key(index)
        guard end > start, t > start else { return result }
        let next = key(index+1)
        if t == end { return next }
        let fraction = Float((t-start) / (end-start))
        for i in result.indices { result[i] += (next[i]-result[i]) * fraction }
        return result
    }

    static func requested(_ option: String?, rig: FaceRig?) throws -> Bool {
        guard let option else { return false }
        guard let rig, ["source","fitted"].contains(option) else {
            throw StudioError("Use --lip-contact source or fitted with --rig.")
        }
        if option == "fitted" { _ = try rig.lipCalibration() }
        return option == "fitted"
    }
}

import CryptoKit
import Foundation

/// Independent corrections for the bundled S-11 morph rig. The optional
/// runtime profile contains only calibration data. Tracks keep the source keys.
public struct S11Fit: Equatable, Sendable {
    public var lips: Bool
    public var blinks: Bool
    public static let source = S11Fit()
    public static let fitted = S11Fit(lips:true,blinks:true)

    public init(lips: Bool = false, blinks: Bool = false) {
        self.lips = lips
        self.blinks = blinks
    }

    static func requested(lips: String?, blinks: String?, rig: FaceRig?) throws -> Self {
        func enabled(_ option: String?, _ flag: String) throws -> Bool {
            guard let option else { return false }
            guard rig != nil, ["source","fitted"].contains(option) else {
                throw StudioError("Use \(flag) source or fitted with --rig.")
            }
            return option == "fitted"
        }
        let fit = try Self(lips:enabled(lips,"--lip-contact"),blinks:enabled(blinks,"--blink-contact"))
        if fit != .source { _ = try rig?.contactCalibration() }
        return fit
    }
}

/// Project the 52 deltas onto a signed vertical gap in head-local millimetres.
/// Each pair addresses the original POSITION accessor before UV expansion.
private struct Gap: Sendable {
    let rest: Double
    let travel: [Double]

    init(_ pairs: [(Int,Int,Double)], base: [Point], samples: [[(Int,Point)]], slots: [Int]) {
        var coefficient = [Int:Double]()
        var neutral = 0.0
        let total = pairs.reduce(0.0) { $0 + $1.2 }
        for (upper,lower,weight) in pairs {
            let scale = weight * 1000 / total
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
    }

    func measure(_ row: [Float]) -> Double {
        var distance = rest
        for i in travel.indices { distance += Double(row[i]) * travel[i] }
        return distance
    }
}

private struct Eyelid: Sendable {
    let gap: Gap
    let blink, wide, squint, cheek, up, inward, outward: Int

    init?(gap: Gap, left: Bool) {
        self.gap = gap
        blink = (left ? Shape.eyeBlinkLeft : .eyeBlinkRight).rawValue
        wide = (left ? Shape.eyeWideLeft : .eyeWideRight).rawValue
        squint = (left ? Shape.eyeSquintLeft : .eyeSquintRight).rawValue
        cheek = (left ? Shape.cheekSquintLeft : .cheekSquintRight).rawValue
        up = (left ? Shape.eyeLookUpLeft : .eyeLookUpRight).rawValue
        inward = (left ? Shape.eyeLookInLeft : .eyeLookInRight).rawValue
        outward = (left ? Shape.eyeLookOutLeft : .eyeLookOutRight).rawValue
        guard gap.travel[blink] < 0, gap.travel[wide] > 0,
              gap.travel[squint] < 0, gap.travel[cheek] < 0 else { return nil }
    }

    func close(_ row: inout [Float]) {
        // Keep intentional open expressions and partial squints. Blend into
        // the full correction through the closing half of each blink.
        let amount = Double(row[blink])
        guard amount > 0.45 else { return }
        let t = min(1,(amount-0.45)/0.5)
        let influence = t*t*(3-2*t)
        // Match the authored blink at this weight. At strong gaze angles
        // the cornea protrudes through the seam even when its centre closes.
        // The extra millimetres are calibrated against S-11 visibility rays.
        let vertical = Double(row[up])
        let lateral = Double(row[inward])-Double(row[outward])
        let target = gap.rest + amount*gap.travel[blink] - 2.25*vertical*vertical - 1.25*lateral*lateral
        var remaining = (gap.measure(row)-target) * influence
        guard remaining > 1e-6 else { return }
        // Release opposing eyeWide first. Only residual clearance uses a
        // squint, with limited cheek support at extreme angles. These three
        // shapes leave the eyeball and cornea stationary. The blink and gaze
        // shapes themselves move both, so their original keys stay intact.
        for (slot,direction,limit) in [(wide,-1.0,Double(row[wide])),
                                      (squint,1.0,1-Double(row[squint])),
                                      (cheek,1.0,min(0.34,1-Double(row[cheek])))] where remaining > 1e-6 {
            let movement = -gap.travel[slot]*direction
            let change = min(limit,remaining/movement)
            row[slot] = Float(Double(row[slot])+direction*change)
            remaining -= movement*change
        }
    }
}

/// Never assume another mesh with matching names or channels has the same
/// landmarks, neutral gaps or direction of travel as this FaceNinja adaptation.
struct S11Contact: Sendable {
    private static let fingerprint = "de4318a108256ad6993a249f5da1e52e1e854dfd32607445036e6aaac46196c1"
    private static let rigSize = 43_995_512
    private let digest: [UInt8]
    private let lips: Gap
    private let left, right: Eyelid

    init?(data: Data, base: [Point], samples: [[(Int,Point)]], slots: [Int]) {
        guard data.count == Self.rigSize else { return nil }
        digest = Array(SHA256.hash(data:data))
        guard digest.map({ String(format:"%02x",$0) }).joined() == Self.fingerprint else { return nil }
        func gap(_ pairs: [(Int,Int,Double)]) -> Gap {
            Gap(pairs,base:base,samples:samples,slots:slots)
        }
        lips = gap([(683,1288,1),(718,1320,2),(781,1368,4),(13010,13601,2),(12978,13569,1)])
        guard lips.travel[Shape.mouthClose.rawValue] < 0, lips.travel[Shape.mouthShrugLower.rawValue] < 0,
              let left = Eyelid(gap:gap([(15682,15654,1)]),left:true),
              let right = Eyelid(gap:gap([(3429,3403,1)]),left:false) else { return nil }
        self.left = left
        self.right = right
    }

    func separation(_ row: [Float]) -> Double { lips.measure(row) }

    /// The host reader pins the complete, deterministic profile and the
    /// original rig separately. A layout change requires a new reviewed pin.
    func portable(_ rig: FaceRig.Summary) throws -> Data {
        guard rig.node == 0, rig.headJoint == 2, rig.primitives == 6,
              rig.vertices == 32_211, rig.triangles == 62_498,
              rig.targetNames == FaceStyle.channels, rig.slots == Array(0..<52) else {
            throw StudioError("Use the bundled S11.glb to fit lips or blinks.")
        }
        let credit = Data("""
        S-11 sample head by FaceNinja (https://faceninja.net/), CC BY 4.0.
        https://creativecommons.org/licenses/by/4.0/
        Source: https://huggingface.co/datasets/faceninjahq/sample-heads/tree/4b3804cf57f69fdeacd3a73899f26d7bddda4155/heads/S-11
        Face Animation Studio adapted the fictional adult bust with sparse morphs, omitted morph normals,
        a smaller skin normal map, mouth shading and a two-joint skin. This profile derives vertical
        lip and eyelid travel from that adaptation. No endorsement is implied.
        Keep this credit and identify further changes. See Examples/S11-LICENSE.txt.
        """.utf8)
        var bytes = Data("FS11".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var raw = value.littleEndian
            withUnsafeBytes(of:&raw) { bytes.append(contentsOf:$0) }
        }
        for item in [1,Self.rigSize,rig.vertices,rig.triangles,rig.node,2,rig.primitives,rig.slots.count,credit.count] {
            append(UInt32(item))
        }
        bytes.append(contentsOf:digest)
        bytes.append(contentsOf:rig.slots.map { UInt8($0) })
        append(UInt32(0))
        for gap in [lips,left.gap,right.gap] {
            guard gap.travel.count == 52, gap.rest.isFinite, gap.travel.allSatisfy({ $0.isFinite }) else {
                throw StudioError("Invalid S-11 contact profile.")
            }
            append(gap.rest.bitPattern)
            for travel in gap.travel { append(travel.bitPattern) }
        }
        bytes.append(credit)
        return bytes
    }

    func fit(_ row: [Float], using options: S11Fit) -> [Float] {
        var output = options.lips ? fitLips(row) : row
        if options.blinks {
            left.close(&output)
            right.close(&output)
        }
        return output
    }

    /// S-11's mouthClose cancels the travel of an open jaw. The speech
    /// driver already closes the jaw for M/B/P and F/V. Only release as much
    /// excess travel as needed, keeping natural compression on a seal and
    /// room for the rolled lower lip under the upper teeth on a fricative.
    private func fitLips(_ row: [Float]) -> [Float] {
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
            let release = min(available,excess / -lips.travel[i])
            output[i] = Float(Double(row[i]) - release)
            excess += release * lips.travel[i]
        }
        return output
    }

    /// Fit the keys before interpolation, just like the exported glTF
    /// LINEAR sampler. A final partial interval ends at the exact take time.
    func sample(seconds: Double, duration: Double, fit options: S11Fit, frame: (Int) -> [Float]) -> [Float] {
        func key(_ index: Int) -> [Float] {
            fit(frame(index),using:options)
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

}

extension FaceRig {
    /// Export the same calibration for every performance on this rig. No
    /// project, timeline, texture, mesh or filesystem path enters the profile.
    public func exportContactProfile(to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "facefit",
              !FileManager.default.fileExists(atPath:url.path) else {
            throw StudioError("Choose a new .facefit file for the contact profile.")
        }
        let bytes = try contactCalibration().portable(summary)
        try Task.checkCancellation()
        try bytes.write(to:url,options:.withoutOverwriting)
    }
}

import Foundation
import Accelerate

/// Mono 16-bit PCM WAV, the only audio form a capture bundle holds.
public enum WAV {
    public static let headerBytes = 44
    /// Mono PCM16 stores the byte rate (twice the sample rate) as a UInt32.
    public static let sampleRates = 1...Int(UInt32.max / 2)

    public static func header(sampleRate: Int, sampleCount: Int) -> Data {
        var data = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        put(UInt32(36 + sampleCount * 2))
        data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(sampleRate)); put(UInt32(sampleRate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(Data("data".utf8))
        put(UInt32(sampleCount * 2))
        return data
    }

    public static func encode(_ samples: [Int16], sampleRate: Int) -> Data {
        var data = header(sampleRate: sampleRate, sampleCount: samples.count)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Reads a mono PCM16 file. Other layouts are rejected by name.
    public static func decode(_ data: Data) throws -> (sampleRate: Int, samples: [Int16]) {
        guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
              data.subdata(in: data.startIndex+8..<data.startIndex+12) == Data("WAVE".utf8) else {
            throw CaptureError("The audio is not a RIFF WAVE file.")
        }
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o+2) << 16 }
        var offset = 12, rate: Int?
        while offset + 8 <= bytes.count {
            let name = String(decoding: bytes[offset..<offset+4], as: UTF8.self)
            let size = u32(offset+4)
            let body = offset + 8
            guard body + size <= bytes.count else { break }
            if name == "fmt " {
                guard size >= 16, u16(body) == 1, u16(body+2) == 1, u16(body+14) == 16 else {
                    throw CaptureError("The audio must be mono 16-bit PCM.")
                }
                rate = u32(body+4)
            } else if name == "data" {
                guard let rate, sampleRates.contains(rate), size % 2 == 0 else {
                    throw CaptureError("The audio has a data chunk before a valid format chunk.")
                }
                let samples = [Int16](unsafeUninitializedCapacity: size/2) { buffer, used in
                    bytes.withUnsafeBytes {
                        UnsafeMutableRawBufferPointer(buffer).copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[body..<body+size]))
                    }
                    used = size/2
                }
                return (rate, samples)
            }
            offset = body + size + (size & 1)
        }
        throw CaptureError("The audio has no complete data chunk.")
    }

    /// Band-limited resampling with a Hann-windowed sinc, 16 zero crossings each side,
    /// evaluated at 64 sub-sample phases.
    public static func resample(_ input: UnsafeBufferPointer<Int16>, from source: Double, to target: Double) -> [Int16] {
        checkedResample(input, from: source, to: target) ?? []
    }

    /// An unsupported rate must be distinguishable from a valid empty overlap.
    static func checkedResample(_ input: UnsafeBufferPointer<Int16>, from source: Double, to target: Double) -> [Int16]? {
        guard source.isFinite, target.isFinite, source > 0, target > 0 else { return nil }
        let ratio = source / target
        let cutoff = min(1, target / source) * 0.92
        let half = 16.0 / cutoff
        // Rate fields alone must not cause an oversized filter or output allocation.
        // A 1 MiB coefficient table covers even 384 kHz input at 24 kHz output.
        let phases = 64
        let maxWidth = (1 << 20) / (phases * MemoryLayout<Float>.stride)
        guard let reach = Int(exactly: half.rounded(.up)), reach <= (maxWidth - 1) / 2,
              let count = Int(exactly: (Double(input.count) / ratio).rounded(.down)),
              count <= (CaptureBundle.maximumBytes - headerBytes) / 2 else { return nil }
        guard count > 0 else { return [] }
        if source == target { return Array(input) }
        let width = 2 * reach + 1
        var table = [Float](repeating: 0, count: phases * width)
        for phase in 0..<phases {
            var total = 0.0
            var row = [Double](repeating: 0, count: width)
            for tap in 0..<width {
                let x = Double(tap - reach) - Double(phase) / Double(phases)
                guard abs(x) < half else { continue }
                let angle = Double.pi * x * cutoff
                let sinc = abs(angle) < 1e-9 ? 1 : sin(angle) / angle
                row[tap] = sinc * (0.5 + 0.5 * cos(Double.pi * x / half))
                total += row[tap]
            }
            for tap in 0..<width { table[phase * width + tap] = Float(row[tap] / total) }
        }
        var output = [Int16](repeating: 0, count: count)
        let last = input.count - 1, block = 16_384
        var window = [Float]()
        for blockStart in stride(from: 0, to: count, by: block) {
            let blockEnd = min(count, blockStart + block)
            // The input this block reads, as floats. Samples past either end repeat the edge value.
            let low = Int((Double(blockStart) * ratio).rounded(.down)) - reach
            let high = Int((Double(blockEnd - 1) * ratio).rounded(.down)) + 1 + reach
            window.removeAll(keepingCapacity: true)
            window.reserveCapacity(high - low + 1)
            for at in low...high { window.append(Float(input[min(last, max(0, at))])) }
            for index in blockStart..<blockEnd {
                let centre = Double(index) * ratio
                var base = Int(centre.rounded(.down))
                var phase = Int(((centre - Double(base)) * Double(phases)).rounded())
                if phase == phases { phase = 0; base += 1 }
                var sum: Float = 0
                window.withUnsafeBufferPointer { samples in
                    table.withUnsafeBufferPointer { weights in
                        if let samples = samples.baseAddress, let weights = weights.baseAddress {
                            vDSP_dotpr(samples + (base - reach - low), 1, weights + phase * width, 1, &sum, vDSP_Length(width))
                        }
                    }
                }
                output[index] = Int16(max(-32768, min(32767, sum.rounded())))
            }
        }
        return output
    }

    public static func resample(_ input: [Int16], from source: Double, to target: Double) -> [Int16] {
        input.withUnsafeBufferPointer { resample($0, from: source, to: target) }
    }
}

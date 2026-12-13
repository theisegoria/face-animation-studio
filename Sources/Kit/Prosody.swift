import Foundation

struct Prosody: Codable, Sendable, Equatable {
    let energy: Float
    let pitchHz: Float
    var low: Float?
    var high: Float?
    var accent: Float { min(1, energy * (0.7 + min(0.7, pitchHz / 400))) }

    // 40 ms YIN analysis with a 20 ms hop. Decimate by three using a short averaging filter.
    static func read(_ data: Data, duration: Double) throws -> [Prosody] {
        guard data.count >= 44, data.count < 31_000_000 else { throw StudioError("Expected a 24 kHz mono speech WAV.") }
        let bytes = Array(data)
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | (Int(bytes[offset+1]) << 8) }
        func u32(_ offset: Int) -> Int { u16(offset) | (u16(offset+2) << 16) }
        func tag(_ offset: Int) -> String { String(decoding: bytes[offset..<(offset+4)], as: UTF8.self) }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else { throw StudioError("Invalid WAVE header.") }
        var cursor = 12, valid = false
        var payload: Range<Int>?
        while cursor + 8 <= bytes.count {
            let id = tag(cursor)
            let n = u32(cursor+4)
            cursor += 8
            guard cursor + n <= bytes.count else { throw StudioError("Truncated WAVE chunk.") }
            if id == "fmt ", n >= 16 {
                valid = u16(cursor) == 1 && u16(cursor+2) == 1 && u32(cursor+4) == 24000 &&
                    u16(cursor+12) == 2 && u16(cursor+14) == 16
            }
            if id == "data" { payload = cursor..<(cursor+n) }
            cursor += n + (n % 2)
        }
        guard valid, let payload, payload.count >= 6, payload.count.isMultiple(of: 2),
              abs(Double(payload.count) / 48000 - duration) <= 0.04 else {
            throw StudioError("Use signed PCM16 mono at 24 kHz with the same duration as the line (within 40 ms).")
        }
        var samples: [Float] = []
        samples.reserveCapacity(payload.count / 6)
        for offset in stride(from: payload.lowerBound, through: payload.upperBound - 6, by: 6) {
            let a = Int16(truncatingIfNeeded: u16(offset))
            let b = Int16(truncatingIfNeeded: u16(offset+2))
            let c = Int16(truncatingIfNeeded: u16(offset+4))
            samples.append((Float(a) + Float(b) + Float(c)) / 98304)
        }
        var result: [Prosody] = []
        for start in stride(from: 0, to: samples.count, by: 160) {
            let end = min(start + 320, samples.count)
            let rms = sqrt(samples[start..<end].reduce(0) { $0 + $1 * $1 } / Float(end-start))
            let energy = min(1, max(0, (20 * log10(max(rms, 0.00001)) + 52) / 46))
            var hz: Float = 0
            if energy > 0.1, end - start >= 256 {
                var cumulative: Float = 0
                var previous: Float = 1
                for lag in 1...124 {
                    var difference: Float = 0
                    for i in start..<(start+128) {
                        let delta = samples[i] - samples[i+lag]
                        difference += delta * delta
                    }
                    cumulative += difference
                    let normalized = cumulative > 0 ? difference * Float(lag) / cumulative : 1
                    if lag > 17, previous < 0.16, normalized >= previous {
                        hz = 8000 / Float(lag - 1)
                        break
                    }
                    previous = normalized
                }
            }
            let audio = samples[start..<min(samples.count,start+160)]
            result.append(Prosody(energy: energy, pitchHz: hz, low: audio.min(), high: audio.max()))
        }
        return result
    }
}

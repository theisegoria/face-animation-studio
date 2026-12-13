import Foundation
import simd
import CompanionFormat

/// A deterministic `.facecapture` made by code, for tests and the app's replay mode.
/// No sensor took part. See iOS/docs/FIXTURES.md for the signal it holds.
public enum SyntheticFaceCapture {
    public static let captureId = UUID(uuidString: "5F4C4150-0000-4000-8000-000000000001") ?? UUID()
    public static let firstTimestamp = 1000.0
    public static let neutralSeconds = 1.5
    public static let sampleRate = 48_000
    public static let yawAmplitude = 0.3, yawHertz = 0.5
    public static let jawHertz = 4.0
    public static let blinkPeriod = 2.7, blinkHalfWidth = 0.1
    public static let saccadePeriod = 0.8
    public static let toneHertz = 440.0
    /// The head pose held during the neutral window, so the importer has something to remove.
    public static let restPitch: Float = -0.05, restYaw: Float = 0.1

    /// Head yaw in radians at `t` seconds from the first frame.
    public static func yaw(at t: Double) -> Double {
        t < neutralSeconds ? 0 : yawAmplitude * sin(2 * .pi * yawHertz * (t - neutralSeconds))
    }

    /// `jawOpen`: the positive half of a 4 Hz sine.
    public static func jawOpen(at t: Double) -> Double {
        t < neutralSeconds ? 0 : max(0, sin(2 * .pi * jawHertz * (t - neutralSeconds)))
    }

    /// Both blink coefficients: a raised cosine 0.2 s wide every 2.7 s.
    public static func blink(at t: Double) -> Double {
        guard t >= neutralSeconds else { return 0 }
        let motion = t - neutralSeconds
        let nearest = (motion / blinkPeriod).rounded() * blinkPeriod
        let distance = abs(motion - nearest)
        return nearest > 0 && distance < blinkHalfWidth ? 0.5 + 0.5 * cos(.pi * distance / blinkHalfWidth) : 0
    }

    /// Eye yaw and pitch in radians. A new pair every 0.8 s, from a fixed hash.
    public static func gazeAngles(at t: Double) -> (yaw: Double, pitch: Double) {
        guard t >= neutralSeconds else { return (0, 0) }
        let index = UInt32((t - neutralSeconds) / saccadePeriod)
        func unit(_ salt: UInt32) -> Double {
            var x = (index &+ 1) &* 0x9E3779B9 &+ salt
            x = (x ^ (x >> 16)) &* 0x7FEB352D
            x = (x ^ (x >> 15)) &* 0x846CA68B
            return Double(x ^ (x >> 16)) / Double(UInt32.max) * 2 - 1
        }
        return (0.2 * unit(11), 0.12 * unit(23))
    }

    /// The unit gaze vector the importer should recover for either eye.
    public static func gaze(at t: Double) -> SIMD3<Float> {
        let angles = gazeAngles(at: t)
        return eyeRotation(angles).act(SIMD3<Float>(0, 0, 1))
    }

    /// Frames that carry an audio click: one per second after the neutral window.
    public static func clickFrames(seconds: Double, rate: Int = 60) -> [Int] {
        let first = Int((neutralSeconds * Double(rate)).rounded())
        return Array(stride(from: first, to: Int(seconds * Double(rate)), by: rate))
    }

    private static func eyeRotation(_ angles: (yaw: Double, pitch: Double)) -> simd_quatf {
        simd_quatf(angle: Float(angles.yaw), axis: [0, 1, 0]) * simd_quatf(angle: Float(angles.pitch), axis: [1, 0, 0])
    }

    static func rest() -> simd_quatf {
        simd_quatf(angle: restYaw, axis: [0, 1, 0]) * simd_quatf(angle: restPitch, axis: [1, 0, 0])
    }

    public static func frame(_ index: Int, rate: Int = 60) -> FaceFrame {
        let t = Double(index) / Double(rate)
        var coefficients = [Float](repeating: 0, count: FaceFrame.coefficientCount)
        func set(_ name: String, _ value: Double) {
            if let slot = FaceFrame.blendShapeNames.firstIndex(of: name) { coefficients[slot] = Float(value) }
        }
        set("jawOpen", jawOpen(at: t))
        set("eyeBlinkLeft", blink(at: t))
        set("eyeBlinkRight", blink(at: t))
        var head = simd_float4x4(rest() * simd_quatf(angle: Float(yaw(at: t)), axis: [0, 1, 0]))
        head.columns.3 = [0.01, -0.02, -0.4, 1]
        let eye = eyeRotation(gazeAngles(at: t))
        var left = simd_float4x4(eye), right = simd_float4x4(eye)
        left.columns.3 = [0.032, 0.027, 0.025, 1]
        right.columns.3 = [-0.032, 0.027, 0.025, 1]
        return FaceFrame(timestamp: firstTimestamp + t, tracked: true, cameraNormal: true, coefficients: coefficients,
                         head: head, leftEye: left, rightEye: right, lookAt: eye.act(SIMD3<Float>(0, 0, 1)))
    }

    /// The 440 Hz tone with a 1 ms click at the start of each click frame.
    public static func audio(seconds: Double, rate: Int = 60) -> [Int16] {
        let count = Int((seconds * Double(sampleRate)).rounded())
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            samples[i] = Int16((0.2 * sin(2 * .pi * toneHertz * Double(i) / Double(sampleRate)) * 32767).rounded())
        }
        for frame in clickFrames(seconds: seconds, rate: rate) {
            let start = frame * sampleRate / rate
            for i in start..<min(count, start + sampleRate / 1000) { samples[i] = 29_491 }
        }
        return samples
    }

    public static let prompt = FaceCaptureStudio.Prompt(text: "Hold the door.", language: "en", emotion: "neutral",
                                                         scriptLine: 1)

    /// `seconds` of capture at `rate` frames per second: `seconds × rate + 1` frames.
    public static func make(seconds: Double = 10, rate: Int = 60, audio withAudio: Bool = true) throws -> FaceCapture {
        let count = Int((seconds * Double(rate)).rounded()) + 1
        let frames = (0..<count).map { frame($0, rate: rate) }
        let samples = withAudio ? audio(seconds: seconds, rate: rate) : []
        let last = frames[count-1].timestamp
        let speech = withAudio ? samples.withUnsafeBufferPointer {
            FaceCapture.speechCopy(of: $0, sampleRate: sampleRate, firstSampleTime: firstTimestamp,
                                   from: firstTimestamp, to: last)
        } : nil
        let studio = FaceCaptureStudio(
            prompt: prompt, frameCount: count, durationSeconds: last - firstTimestamp,
            neutral: .init(start: 0, end: min(neutralSeconds, last - firstTimestamp)),
            videoFormat: .init(fps: rate, width: 1280, height: 720),
            audio: withAudio ? .init(sampleRate: sampleRate, channels: 1, firstSampleTime: firstTimestamp) : nil,
            take: 1, droppedFrames: 0)
        return try FaceCapture(
            captureId: captureId, createdAt: Date(timeIntervalSince1970: 1_797_120_000),
            app: .init(name: "Face Capture", version: "0.1.0", build: "1"),
            device: .init(model: "synthetic", systemVersion: "27.0", capabilities: []),
            clock: .init(source: "synthetic", unit: "s", audio: withAudio ? "synthetic" : nil),
            notes: "Synthetic fixture. No face or voice was recorded.",
            studio: studio, frames: frames, audio: withAudio ? WAV.encode(samples, sampleRate: sampleRate) : nil,
            speech: speech)
    }
}

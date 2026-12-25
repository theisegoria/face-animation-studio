import Foundation
import simd

/// One recorded face sample: a timestamp, two flags and 103 floats.
public struct FaceFrame: Sendable, Equatable {
    public static let coefficientCount = 52
    /// 52 coefficients, three column-major 4×4 transforms (head, left eye, right eye) and lookAtPoint.
    public static let floatCount = 103
    /// Bytes of one record in `frames.bin`.
    public static let recordBytes = 8 + 4 + floatCount * 4
    public static let trackedFlag: UInt32 = 1
    public static let cameraNormalFlag: UInt32 = 2

    /// Seconds on the capture clock named in the manifest.
    public var timestamp: Double
    /// Bit 0: the face is tracked. Bit 1: camera tracking is normal.
    public var flags: UInt32
    public var values: [Float]

    public init(timestamp: Double, flags: UInt32, values: [Float]) {
        self.timestamp = timestamp; self.flags = flags
        // A short or long row is padded or cut, so a frame always has the fixed layout.
        self.values = values.count == Self.floatCount ? values
            : Array((values + [Float](repeating: 0, count: Self.floatCount)).prefix(Self.floatCount))
    }

    public init(timestamp: Double, tracked: Bool, cameraNormal: Bool, coefficients: [Float],
                head: simd_float4x4, leftEye: simd_float4x4, rightEye: simd_float4x4, lookAt: SIMD3<Float>) {
        var values = Array((coefficients + [Float](repeating: 0, count: Self.coefficientCount)).prefix(Self.coefficientCount))
        values.reserveCapacity(Self.floatCount)
        for matrix in [head, leftEye, rightEye] {
            for column in 0..<4 { for row in 0..<4 { values.append(matrix[column][row]) } }
        }
        values += [lookAt.x, lookAt.y, lookAt.z]
        self.init(timestamp: timestamp,
                  flags: (tracked ? Self.trackedFlag : 0) | (cameraNormal ? Self.cameraNormalFlag : 0), values: values)
    }

    public var isTracked: Bool { flags & Self.trackedFlag != 0 }
    public var isCameraNormal: Bool { flags & Self.cameraNormalFlag != 0 }
    public var coefficients: ArraySlice<Float> { values[0..<52] }
    public var head: simd_float4x4 { matrix(52) }
    public var leftEye: simd_float4x4 { matrix(68) }
    public var rightEye: simd_float4x4 { matrix(84) }
    public var lookAt: SIMD3<Float> { SIMD3(values[100], values[101], values[102]) }

    private func matrix(_ start: Int) -> simd_float4x4 {
        simd_float4x4((0..<4).map { column in
            SIMD4(values[start+column*4], values[start+column*4+1], values[start+column*4+2], values[start+column*4+3])
        })
    }

    /// ARKit's 52 blend shape names in the studio's channel order (alphabetical).
    public static let blendShapeNames: [String] = [
        "browDownLeft", "browDownRight", "browInnerUp", "browOuterUpLeft", "browOuterUpRight",
        "cheekPuff", "cheekSquintLeft", "cheekSquintRight",
        "eyeBlinkLeft", "eyeBlinkRight", "eyeLookDownLeft", "eyeLookDownRight",
        "eyeLookInLeft", "eyeLookInRight", "eyeLookOutLeft", "eyeLookOutRight", "eyeLookUpLeft", "eyeLookUpRight",
        "eyeSquintLeft", "eyeSquintRight", "eyeWideLeft", "eyeWideRight",
        "jawForward", "jawLeft", "jawOpen", "jawRight",
        "mouthClose", "mouthDimpleLeft", "mouthDimpleRight", "mouthFrownLeft", "mouthFrownRight", "mouthFunnel",
        "mouthLeft", "mouthLowerDownLeft", "mouthLowerDownRight", "mouthPressLeft", "mouthPressRight",
        "mouthPucker", "mouthRight", "mouthRollLower", "mouthRollUpper", "mouthShrugLower", "mouthShrugUpper",
        "mouthSmileLeft", "mouthSmileRight", "mouthStretchLeft", "mouthStretchRight",
        "mouthUpperUpLeft", "mouthUpperUpRight", "noseSneerLeft", "noseSneerRight", "tongueOut"
    ]
}

/// The phone's take review and the Mac importer use the same capture clock.
/// All positions after initialization are relative to the first recorded frame.
public struct FaceTrackingClock: Sendable {
    public static let gapSeconds = 0.1
    public static let halfMicrosecond = 0.0000005
    public let duration, roundoff: Double
    public var bridgeLimit: Double { Self.gapSeconds + roundoff }

    public init(first: Double, last: Double) {
        duration = last - first
        // 1000.1 - 1000 can exceed 0.1. Absorb only clock roundoff, capped
        // at half a tick of the Mac track's microsecond time base.
        roundoff = min(Self.halfMicrosecond, max(first.ulp, last.ulp, duration.ulp))
    }

    /// Visit long intervals without a tracked face, including either end of
    /// the take. Camera quality alone doesn't determine pose availability.
    public func visitGaps(in trackedTimes: some Sequence<Double>, _ report: (Double, Double) -> Void) {
        var previous = 0.0
        for time in trackedTimes {
            if time - previous > bridgeLimit { report(previous, time) }
            previous = time
        }
        if duration - previous > bridgeLimit { report(previous, duration) }
    }
}

/// `frames.bin`: a 16-byte header, then one fixed-size little-endian record per frame.
public enum FaceFrameFile {
    public static let magic = Data("FCAP".utf8)
    public static let version: UInt32 = 1
    public static let headerBytes = 16
    /// A coefficient may leave 0…1 by this much before the file is rejected.
    public static let coefficientSlack: Float = 0.001

    public static func header(count: Int) -> Data {
        var data = magic
        for word in [version, UInt32(count), UInt32(FaceFrame.floatCount)] {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func record(_ frame: FaceFrame) -> Data {
        var data = Data(capacity: FaceFrame.recordBytes)
        append(frame, to: &data)
        return data
    }

    static func append(_ frame: FaceFrame, to data: inout Data) {
        withUnsafeBytes(of: frame.timestamp.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: frame.flags.littleEndian) { data.append(contentsOf: $0) }
        // Every Apple platform this runs on is little-endian, as is the file.
        frame.values.withUnsafeBytes { data.append(contentsOf: $0) }
    }

    public static func encode(_ frames: [FaceFrame]) -> Data {
        var data = header(count: frames.count)
        data.reserveCapacity(headerBytes + frames.count * FaceFrame.recordBytes)
        for frame in frames { append(frame, to: &data) }
        return data
    }

    /// Decodes and validates a whole file. Every rejection names what was wrong and where.
    public static func decode(_ data: Data) throws -> [FaceFrame] {
        var frames = [FaceFrame]()
        frames.reserveCapacity(data.count / FaceFrame.recordBytes)
        try visit(data) { frames.append($0) }
        return frames
    }

    /// Validate a mapped recording without keeping an array of all its samples.
    public static func visit(_ data: Data, _ body: (FaceFrame) -> Void) throws {
        guard data.count >= headerBytes, data.prefix(4) == magic else {
            throw CaptureError("frames.bin does not start with the FCAP magic.")
        }
        func word(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard word(4) == version else {
            throw CaptureError("frames.bin is version \(word(4)), but this reader reads version \(version).")
        }
        guard word(12) == UInt32(FaceFrame.floatCount) else {
            throw CaptureError("frames.bin has \(word(12)) floats per frame, not \(FaceFrame.floatCount).")
        }
        let count = Int(word(8))
        let stored = (data.count - headerBytes) / FaceFrame.recordBytes
        guard data.count == headerBytes + count * FaceFrame.recordBytes else {
            throw CaptureError("Frame count mismatch: the frames.bin header says \(count) frames, but the file holds \(stored) (\(data.count) bytes).")
        }
        var previous = -Double.infinity
        try data.withUnsafeBytes { bytes in
            for index in 0..<count {
                let start = headerBytes + index * FaceFrame.recordBytes
                let time = Double(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: start, as: UInt64.self)))
                let flags = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start+8, as: UInt32.self))
                let values = [Float](unsafeUninitializedCapacity: FaceFrame.floatCount) { buffer, used in
                    UnsafeMutableRawBufferPointer(buffer).copyMemory(
                        from: UnsafeRawBufferPointer(rebasing: bytes[(start+12)..<(start+FaceFrame.recordBytes)]))
                    used = FaceFrame.floatCount
                }
                guard time.isFinite else {
                    throw CaptureError("Frame \(index) has a non-finite timestamp.")
                }
                guard time > previous else {
                    throw CaptureError("Timestamps are not strictly increasing at frame \(index) (\(time) after \(previous)).")
                }
                previous = time
                for (slot, value) in values.enumerated() {
                    guard value.isFinite else {
                        throw CaptureError("Frame \(index) has a non-finite value in float \(slot).")
                    }
                    if slot < FaceFrame.coefficientCount, value < -coefficientSlack || value > 1 + coefficientSlack {
                        throw CaptureError("Frame \(index) coefficient \(FaceFrame.blendShapeNames[slot]) is \(value), outside 0 to 1.")
                    }
                }
                body(FaceFrame(timestamp: time, flags: flags, values: values))
            }
        }
    }
}

/// Appends frames to `frames.bin` as they arrive and fixes the header count at the end.
public final class FaceFrameWriter {
    private let handle: FileHandle
    public private(set) var count = 0

    public init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: FaceFrameFile.header(count: 0)) else {
            throw CaptureError("Could not create \(url.lastPathComponent).")
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    public func append(_ frames: [FaceFrame]) throws {
        guard !frames.isEmpty else { return }
        var data = Data(capacity: frames.count * FaceFrame.recordBytes)
        for frame in frames { FaceFrameFile.append(frame, to: &data) }
        try handle.write(contentsOf: data)
        count += frames.count
    }

    public func finish() throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: FaceFrameFile.header(count: count))
        try handle.synchronize()
        try handle.close()
    }
}

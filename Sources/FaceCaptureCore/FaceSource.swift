import Foundation
import CompanionFormat

/// A run of mono PCM16 samples with the capture-clock time of its first sample.
public struct AudioChunk: Sendable, Equatable {
    public var time: Double
    public var sampleRate: Int
    public var samples: [Int16]
    /// Which path delivered it, recorded in the manifest's `clock.audio`.
    public var path: String
    public init(time: Double, sampleRate: Int, samples: [Int16], path: String) {
        self.time = time; self.sampleRate = sampleRate; self.samples = samples; self.path = path
    }
}

public struct FaceSourceInfo: Sendable, Equatable {
    public var videoFormat: FaceCaptureStudio.VideoFormat
    public var clockSource: String
    public var device: CaptureManifest.Device
    public init(videoFormat: FaceCaptureStudio.VideoFormat, clockSource: String, device: CaptureManifest.Device) {
        self.videoFormat = videoFormat; self.clockSource = clockSource; self.device = device
    }
}

public enum FaceSourceEvent: Sendable {
    case frame(FaceFrame)
    case audio(AudioChunk)
    /// The source cannot continue. The text is shown to the user.
    case failed(String)
    /// A replay reached its end. A live source never sends this.
    case ended
}

/// Where frames and audio come from: the live sensor on a phone, or a replayed bundle.
/// Events arrive on a queue the source owns, and the handler must return quickly.
public protocol FaceSource: AnyObject, Sendable {
    var info: FaceSourceInfo { get }
    func start(_ handler: @escaping @Sendable (FaceSourceEvent) -> Void) throws
    func stop()
    /// Asked once when a take has run for a second without audio. A source with a second
    /// audio path switches to it and returns true.
    func useAudioFallback() -> Bool
}

extension FaceSource {
    public func useAudioFallback() -> Bool { false }
}

/// Replays a capture through the same events a live source sends, at the recorded times.
public final class ReplayFaceSource: FaceSource, @unchecked Sendable {
    public enum Pace: Sendable {
        /// Wait between frames as the recording did.
        case recorded
        /// Send everything as fast as the receiver takes it. For tests.
        case immediate
    }

    public let info: FaceSourceInfo
    private let capture: FaceCapture
    private let pace: Pace
    private let loops: Int
    private let chunk = 1024
    private let lock = NSLock()
    private var running = false
    private var generation = 0

    /// `loops` repeats the capture end to end with timestamps that keep rising.
    public init(_ capture: FaceCapture, pace: Pace = .recorded, loops: Int = 1) {
        self.capture = capture
        self.pace = pace
        self.loops = max(1, loops)
        info = FaceSourceInfo(videoFormat: capture.studio.videoFormat, clockSource: "replay:" + capture.manifest.clock.source,
                              device: capture.manifest.device)
    }

    public convenience init(bundle: URL, pace: Pace = .recorded, loops: Int = 1) throws {
        self.init(try FaceCapture.read(bundle), pace: pace, loops: loops)
    }

    public func start(_ handler: @escaping @Sendable (FaceSourceEvent) -> Void) throws {
        lock.lock()
        guard !running else { lock.unlock(); throw CaptureError("The replay is already running.") }
        running = true
        generation += 1
        let current = generation
        lock.unlock()
        let thread = Thread { [self] in play(current, handler) }
        thread.name = "ReplayFaceSource"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    public func stop() {
        lock.lock()
        running = false
        generation += 1
        lock.unlock()
    }

    private func active(_ current: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return running && generation == current
    }

    private func play(_ current: Int, _ handler: @Sendable (FaceSourceEvent) -> Void) {
        let frames = capture.frames
        guard let first = frames.first, let last = frames.last else { handler(.ended); return }
        let period = 1 / Double(capture.studio.videoFormat.fps)
        let span = last.timestamp - first.timestamp + period
        var wave: (sampleRate: Int, samples: [Int16])?
        if let audio = capture.audio { wave = try? WAV.decode(audio) }
        let audioStart = capture.studio.audio?.firstSampleTime ?? first.timestamp
        let began = Date()
        for loop in 0..<loops {
            let shift = Double(loop) * span
            var sent = 0
            for frame in frames {
                guard active(current) else { return }
                if pace == .recorded {
                    let due = frame.timestamp - first.timestamp + shift
                    let wait = due - Date().timeIntervalSince(began)
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                }
                // Audio up to this frame goes first, as a microphone would deliver it.
                if let wave {
                    let rate = Double(wave.sampleRate)
                    let through = ((frame.timestamp - audioStart) * rate).rounded()
                    let until = Int(min(Double(wave.samples.count), max(0, through)))
                    while sent < until {
                        let end = min(until, sent + chunk)
                        handler(.audio(AudioChunk(time: audioStart + shift + Double(sent) / rate, sampleRate: wave.sampleRate,
                                                  samples: Array(wave.samples[sent..<end]), path: "replay")))
                        sent = end
                    }
                }
                var next = frame
                next.timestamp += shift
                handler(.frame(next))
            }
        }
        guard active(current) else { return }
        lock.lock(); running = false; lock.unlock()
        handler(.ended)
    }
}

/// Turns the linear PCM a microphone delivers into the mono 16-bit samples a capture stores.
public enum PCM {
    /// `bytes` holds `frames` sample frames. Interleaved data mixes every channel into one;
    /// planar data is read from its first channel, which is all a single buffer holds.
    public static func monoInt16(_ bytes: UnsafeRawBufferPointer, frames: Int, channels: Int, bitsPerChannel: Int,
                                 isFloat: Bool, isInterleaved: Bool) -> [Int16] {
        let width = bitsPerChannel / 8
        let mixed = isInterleaved ? max(1, channels) : 1
        guard frames > 0, [2, 4].contains(width), !(isFloat && width != 4),
              bytes.count >= frames * width * mixed else { return [] }
        var output = [Int16](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum = 0.0
            for channel in 0..<mixed {
                let offset = (frame * mixed + channel) * width
                if isFloat {
                    sum += Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))))
                } else if width == 2 {
                    sum += Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32768
                } else {
                    sum += Double(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))) / 2_147_483_648
                }
            }
            let value = sum / Double(mixed)
            output[frame] = value.isFinite ? Int16(max(-32768, min(32767, (value * 32767).rounded()))) : 0
        }
        return output
    }
}

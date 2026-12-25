import Foundation
import CompanionFormat

/// Runs a face source, shows what it sees and records takes from it.
///
/// The same engine drives the live sensor and a replayed bundle, so tests cover the
/// whole path from an event to a sealed `.facecapture`.
public final class CaptureEngine: @unchecked Sendable {
    public enum Phase: Sendable, Equatable {
        case idle
        /// The first seconds of a take: look at the lens with a relaxed face.
        case neutral(remaining: Double)
        case reading
    }

    public enum Quality: String, Sendable {
        case good, limited, noFace
    }

    public struct Bar: Sendable, Equatable {
        public let name: String
        public let value: Float
        public init(name: String, value: Float) { self.name = name; self.value = value }
    }

    public struct Snapshot: Sendable, Equatable {
        public var phase = Phase.idle
        public var quality = Quality.noFace
        /// Audio level from 0 (silence, −60 dBFS or less) to 1 (full scale).
        public var level: Float = 0
        public var hasAudio = false
        /// The eight coefficients that moved most lately, in channel order.
        public var bars = [Bar]()
        public var elapsed = 0.0
        public var frames = 0
        public var droppedFrames = 0
        public var framesPerSecond = 0.0
        public var audioPath: String?
        public var failure: String?
        public var ended = false
        public init() {}
    }

    public static let neutralSeconds = 1.5
    public static let audioGraceSeconds = 1.0

    public let source: FaceSource
    private let lock = NSLock()
    private var state = Snapshot()
    private var recorder: TakeRecorder?
    private var takeStart: Double?
    private var takeHeardAudio = false
    private var askedFallback = false
    private var activity = [Float](repeating: 0, count: FaceFrame.coefficientCount)
    private var latest = [Float](repeating: 0, count: FaceFrame.coefficientCount)
    private var recent = [Double]()
    private var running = false
    private var readingStarted: (@Sendable () -> Void)?
    private var frameTap: (@Sendable (FaceFrame) -> Void)?

    public init(source: FaceSource) { self.source = source }

    public var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        var copy = state
        copy.droppedFrames = recorder?.droppedFrames ?? state.droppedFrames
        return copy
    }

    /// Called on the source's queue when the neutral window ends. The app plays its beep here.
    public func onReadingStarted(_ action: (@Sendable () -> Void)?) {
        lock.lock(); readingStarted = action; lock.unlock()
    }

    /// Sees every frame, recording or not. The live preview link uses it.
    public func onFrame(_ action: (@Sendable (FaceFrame) -> Void)?) {
        lock.lock(); frameTap = action; lock.unlock()
    }

    public func start() throws {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        state = Snapshot()
        lock.unlock()
        do { try source.start { [weak self] in self?.handle($0) } }
        catch {
            lock.lock(); running = false; lock.unlock()
            throw error
        }
    }

    public func stop() {
        stopSource()
        cancelTake()
    }

    /// Release the camera while an already requested save takes ownership of
    /// the writer. The caller must still finish or cancel the current take.
    public func stopSource() {
        source.stop()
        lock.lock(); running = false; lock.unlock()
    }

    public var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return recorder != nil
    }

    /// Starts recording from the next frame.
    public func beginTake(_ configuration: TakeRecorder.Configuration) throws {
        lock.lock()
        let refusal = recorder != nil ? "A take is already recording." : running ? state.failure : "The capture source is not running."
        lock.unlock()
        if let refusal { throw CaptureError(refusal) }
        let next = try TakeRecorder(configuration)
        lock.lock()
        guard recorder == nil, running, state.failure == nil else {
            lock.unlock()
            next.cancel()
            throw CaptureError("The capture source stopped before the take began.")
        }
        recorder = next
        takeStart = nil
        takeHeardAudio = false
        askedFallback = false
        state.phase = .neutral(remaining: Self.neutralSeconds)
        state.elapsed = 0; state.frames = 0; state.droppedFrames = 0; state.audioPath = nil
        lock.unlock()
    }

    /// Stops recording and seals the bundle.
    public func endTake(words: [WordTiming]? = nil) throws -> TakeRecorder.Result {
        try endTake { _ in words }
    }

    /// Stops recording, lets `recognise` read the 24 kHz speech copy, then seals the bundle.
    /// `recognise` is not called for a take without audio. A nil result leaves out `words.json`.
    public func endTake(recognise: (URL) -> [WordTiming]?) throws -> TakeRecorder.Result {
        lock.lock()
        guard let current = recorder else { lock.unlock(); throw CaptureError("No take is recording.") }
        recorder = nil
        state.phase = .idle
        lock.unlock()
        let speech = try current.stop()
        let result = try current.seal(words: speech.flatMap(recognise))
        lock.lock(); state.droppedFrames = result.droppedFrames; lock.unlock()
        return result
    }

    public func cancelTake() {
        lock.lock()
        let current = recorder
        recorder = nil
        state.phase = .idle
        lock.unlock()
        current?.cancel()
    }

    private func handle(_ event: FaceSourceEvent) {
        switch event {
        case .frame(let frame): take(frame)
        case .audio(let chunk): take(chunk)
        case .failed(let message):
            // A failure is terminal for this source. Preserve the writer for
            // endTake, but freeze both streams immediately, even if the app
            // cannot poll the state until the phone returns to the foreground.
            lock.lock()
            if running && state.failure == nil {
                state.failure = message
                state.quality = .noFace
                state.hasAudio = false
                state.level = 0
            }
            lock.unlock()
        case .ended:
            lock.lock(); state.ended = true; lock.unlock()
        }
    }

    private func take(_ frame: FaceFrame) {
        var beep: (@Sendable () -> Void)?
        var fallback = false
        lock.lock()
        guard running, state.failure == nil else { lock.unlock(); return }
        let tap = frameTap
        state.quality = !frame.isTracked ? .noFace : frame.isCameraNormal ? .good : .limited
        if frame.isTracked, frame.values.count == FaceFrame.floatCount {
            for slot in 0..<FaceFrame.coefficientCount {
                let value = frame.values[slot]
                activity[slot] = activity[slot] * 0.92 + abs(value - latest[slot]) + value * 0.02
                latest[slot] = value
            }
        }
        let top = activity.indices.sorted { activity[$0] > activity[$1] }.prefix(8).sorted()
        state.bars = top.map { Bar(name: FaceFrame.blendShapeNames[$0], value: min(1, max(0, latest[$0]))) }
        recent.append(frame.timestamp)
        if recent.count > 30 { recent.removeFirst(recent.count - 30) }
        if let first = recent.first, recent.count > 1, frame.timestamp > first {
            state.framesPerSecond = Double(recent.count - 1) / (frame.timestamp - first)
        }
        let current = recorder
        if current != nil {
            let start = takeStart ?? frame.timestamp
            takeStart = start
            let elapsed = frame.timestamp - start
            state.elapsed = elapsed
            state.frames += 1
            if case .neutral = state.phase {
                if elapsed >= Self.neutralSeconds {
                    state.phase = .reading
                    beep = readingStarted
                } else {
                    state.phase = .neutral(remaining: Self.neutralSeconds - elapsed)
                }
            }
            if !takeHeardAudio, !askedFallback, elapsed >= Self.audioGraceSeconds {
                askedFallback = true
                fallback = true
            }
        }
        current?.append(frame)
        lock.unlock()
        tap?(frame)
        beep?()
        if fallback, source.useAudioFallback() {
            lock.lock(); state.audioPath = "fallback requested"; lock.unlock()
        }
    }

    private func take(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty else { return }
        var sum = 0.0
        for sample in chunk.samples { sum += Double(sample) * Double(sample) }
        let rms = (sum / Double(max(1, chunk.samples.count))).squareRoot() / 32768
        let decibels = 20 * log10(max(rms, 1e-6))
        lock.lock()
        guard running, state.failure == nil else { lock.unlock(); return }
        state.level = Float(min(1, max(0, (decibels + 60) / 60)))
        state.hasAudio = true
        let current = recorder
        if current != nil {
            takeHeardAudio = true
            state.audioPath = chunk.path
        }
        current?.append(chunk)
        lock.unlock()
    }
}

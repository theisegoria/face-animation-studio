import ARKit
import AVFoundation
import CompanionFormat
import FaceCaptureCore

/// What this phone has, read without asking for any permission.
enum DeviceFacts {
    static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static var hasTrueDepth: Bool {
        AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) != nil
    }

    static var hasLiDAR: Bool {
        AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) != nil
    }

    static var tracksFaces: Bool { ARFaceTrackingConfiguration.isSupported }

    static var device: CaptureManifest.Device {
        var capabilities = [String]()
        if hasTrueDepth { capabilities.append("truedepth") }
        if hasLiDAR { capabilities.append("lidar") }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(version.majorVersion).\(version.minorVersion)" + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        return .init(model: model, systemVersion: system, capabilities: capabilities)
    }
}

/// ARKit face tracking with the session's own audio, and an audio engine tap as the second path.
final class LiveFaceSource: NSObject, FaceSource, ARSessionDelegate, @unchecked Sendable {
    static let sessionAudio = "ARSession.audioSampleBuffer"
    static let engineAudio = "AVAudioEngine.hostTime"

    /// ARKit's 52 locations in the studio's channel order, the order of `FaceFrame.blendShapeNames`.
    static let locations: [ARFaceAnchor.BlendShapeLocation] = [
        .browDownLeft, .browDownRight, .browInnerUp, .browOuterUpLeft, .browOuterUpRight,
        .cheekPuff, .cheekSquintLeft, .cheekSquintRight,
        .eyeBlinkLeft, .eyeBlinkRight, .eyeLookDownLeft, .eyeLookDownRight,
        .eyeLookInLeft, .eyeLookInRight, .eyeLookOutLeft, .eyeLookOutRight, .eyeLookUpLeft, .eyeLookUpRight,
        .eyeSquintLeft, .eyeSquintRight, .eyeWideLeft, .eyeWideRight,
        .jawForward, .jawLeft, .jawOpen, .jawRight,
        .mouthClose, .mouthDimpleLeft, .mouthDimpleRight, .mouthFrownLeft, .mouthFrownRight, .mouthFunnel,
        .mouthLeft, .mouthLowerDownLeft, .mouthLowerDownRight, .mouthPressLeft, .mouthPressRight,
        .mouthPucker, .mouthRight, .mouthRollLower, .mouthRollUpper, .mouthShrugLower, .mouthShrugUpper,
        .mouthSmileLeft, .mouthSmileRight, .mouthStretchLeft, .mouthStretchRight,
        .mouthUpperUpLeft, .mouthUpperUpRight, .noseSneerLeft, .noseSneerRight, .tongueOut
    ]

    let session = ARSession()
    let info: FaceSourceInfo
    private let format: ARConfiguration.VideoFormat?
    private let preferredRate: Double?
    private let queue = DispatchQueue(label: "LiveFaceSource", qos: .userInteractive)
    private let lock = NSLock()
    private var handler: (@Sendable (FaceSourceEvent) -> Void)?
    private var last: FaceFrame?
    private var engine: AVAudioEngine?

    /// `preferredRate` asks the audio session for a sample rate. Nil keeps the device's own.
    init(preferredRate: Double? = nil) {
        // 60 frames a second when the camera offers it, otherwise the fastest it has.
        let formats = ARFaceTrackingConfiguration.supportedVideoFormats
        let chosen = formats.first { $0.framesPerSecond == 60 } ?? formats.max { $0.framesPerSecond < $1.framesPerSecond }
        format = chosen
        self.preferredRate = preferredRate
        info = FaceSourceInfo(
            videoFormat: .init(fps: chosen?.framesPerSecond ?? 60, width: Int(chosen?.imageResolution.width ?? 0),
                               height: Int(chosen?.imageResolution.height ?? 0)),
            clockSource: "ARFrame.timestamp", device: DeviceFacts.device)
        super.init()
    }

    func start(_ handler: @escaping @Sendable (FaceSourceEvent) -> Void) throws {
        guard ARFaceTrackingConfiguration.isSupported else {
            throw CaptureError("This iPhone cannot track faces with ARKit.")
        }
        lock.lock(); self.handler = handler; last = nil; lock.unlock()
        if let preferredRate { try? AVAudioSession.sharedInstance().setPreferredSampleRate(preferredRate) }
        let configuration = ARFaceTrackingConfiguration()
        if let format { configuration.videoFormat = format }
        configuration.providesAudioData = true
        configuration.maximumNumberOfTrackedFaces = 1
        configuration.isLightEstimationEnabled = false
        session.delegate = self
        session.delegateQueue = queue
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        session.pause()
        endDelivery()
    }

    private func endDelivery(failure: String? = nil) {
        lock.lock()
        let receiver = handler
        handler = nil
        let running = engine
        engine = nil
        lock.unlock()
        if let failure { receiver?(.failed(failure)) }
        running?.inputNode.removeTap(onBus: 0)
        running?.stop()
    }

    private func send(_ event: FaceSourceEvent) {
        lock.lock(); let handler = handler; lock.unlock()
        handler?(event)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let normal: Bool
        if case .normal = frame.camera.trackingState { normal = true } else { normal = false }
        guard let anchor = frame.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first else {
            // No face: the frame still counts, flagged untracked, holding the last values.
            lock.lock(); let held = last; lock.unlock()
            let values = held?.values ?? [Float](repeating: 0, count: FaceFrame.floatCount)
            send(.frame(FaceFrame(timestamp: frame.timestamp, flags: normal ? FaceFrame.cameraNormalFlag : 0, values: values)))
            return
        }
        let shapes = anchor.blendShapes
        let coefficients = Self.locations.map { shapes[$0]?.floatValue ?? 0 }
        let sample = FaceFrame(timestamp: frame.timestamp, tracked: anchor.isTracked, cameraNormal: normal,
                               coefficients: coefficients, head: anchor.transform, leftEye: anchor.leftEyeTransform,
                               rightEye: anchor.rightEyeTransform, lookAt: anchor.lookAtPoint)
        lock.lock(); last = sample; lock.unlock()
        send(.frame(sample))
    }

    func session(_ session: ARSession, didOutputAudioSampleBuffer audioSampleBuffer: CMSampleBuffer) {
        lock.lock(); let fallback = engine != nil; lock.unlock()
        guard !fallback, let description = CMSampleBufferGetFormatDescription(audioSampleBuffer),
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mFormatID == kAudioFormatLinearPCM, stream.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let block = CMSampleBufferGetDataBuffer(audioSampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = [UInt8](repeating: 0, count: length)
        guard length > 0, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == kCMBlockBufferNoErr else { return }
        let samples = bytes.withUnsafeBytes {
            PCM.monoInt16($0, frames: CMSampleBufferGetNumSamples(audioSampleBuffer), channels: Int(stream.mChannelsPerFrame),
                          bitsPerChannel: Int(stream.mBitsPerChannel),
                          isFloat: stream.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                          isInterleaved: stream.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0)
        }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(audioSampleBuffer))
        guard !samples.isEmpty, time.isFinite else { return }
        send(.audio(AudioChunk(time: time, sampleRate: Int(stream.mSampleRate.rounded()), samples: samples,
                               path: Self.sessionAudio)))
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        endDelivery(failure: error.localizedDescription)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        // ARKit is already paused. Release the fallback microphone now, but
        // keep the interruption-ended notification so we can stop the old session.
        endDelivery(failure: "Camera interrupted. Restart when the camera is available.")
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        lock.lock(); let finished = handler == nil; lock.unlock()
        if finished { session.pause() }
    }

    /// The session sent no audio. Tap the microphone directly and put its host time on the ARKit clock:
    /// both count seconds of the same host clock, so the conversion is a change of unit.
    func useAudioFallback() -> Bool {
        lock.lock(); let active = engine != nil, accepting = handler != nil; lock.unlock()
        guard accepting else { return false }
        guard !active else { return true }
        let next = AVAudioEngine()
        let input = next.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        let rate = Int(format.sampleRate.rounded())
        // iOS 27 deprecates the tap call without an error. Its replacement has no refined Swift
        // name in this SDK, so it is called by its imported one. 100 ms is the smallest buffer it takes.
        // Swift imports its error parameter as an empty placeholder and throws instead.
        let installed: Void? = try? input.__installTap(onBus: 0, bufferSize: AVAudioFrameCount(rate / 10), format: format,
                                                       error: ()) { [weak self] buffer, when in
            guard let self, when.isHostTimeValid, let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let samples = UnsafeRawBufferPointer(start: channels[0], count: count * 4)
            let mono = PCM.monoInt16(samples, frames: count, channels: 1, bitsPerChannel: 32, isFloat: true, isInterleaved: false)
            guard !mono.isEmpty else { return }
            self.send(.audio(AudioChunk(time: AVAudioTime.seconds(forHostTime: when.hostTime), sampleRate: rate,
                                        samples: mono, path: Self.engineAudio)))
        }
        guard installed != nil else { return false }
        do { try next.start() } catch {
            input.removeTap(onBus: 0)
            return false
        }
        lock.lock()
        guard handler != nil else {
            lock.unlock()
            input.removeTap(onBus: 0)
            next.stop()
            return false
        }
        engine = next
        lock.unlock()
        return true
    }
}

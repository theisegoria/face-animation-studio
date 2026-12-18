import AppKit
import QuartzCore

/// Keep the absolute playback clock current on display refreshes. The player or the
/// continuous clock supplies time. Missed callbacks never advance by a fixed step.
@MainActor
final class PlaybackDisplayLink: NSObject {
    private var update: (@MainActor () -> Bool)?
    private let finished: AsyncStream<Void>.Continuation
    private let pulse = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
    private var lastTick = ContinuousClock.now

    private init(_ finished: AsyncStream<Void>.Continuation, update: @escaping @MainActor () -> Bool) {
        self.finished = finished
        self.update = update
    }

    @objc private func tick(_ sender: CADisplayLink) {
        advance()
    }

    private func advance() {
        guard let update else { return }
        lastTick = .now
        if !update() {
            self.update = nil
            finished.finish()
        }
    }

    /// Player timestamps can move backwards briefly just after seeking. Clamp
    /// this playback only, so a subsequent user seek can start earlier.
    static func play(on screen: NSScreen?, from start: Double, through end: Double,
                     position: @escaping @MainActor () -> Double,
                     update: @escaping @MainActor (Double) -> Void) async {
        guard start.isFinite, end.isFinite, start <= end else { return }
        var current = start
        await run(on: screen) {
            let sample = position()
            if sample.isFinite { current = min(end, max(current, sample)) }
            update(current)
            return current < end
        }
    }

    /// Returning false ends playback. Cancellation also tears down the display
    /// link when a window is closed or a playhead is moved while the screen sleeps.
    static func run(on screen: NSScreen?, update: @escaping @MainActor () -> Bool) async {
        guard !Task.isCancelled else { return }
        let (events, done) = AsyncStream<Void>.makeStream()
        let driver = PlaybackDisplayLink(done, update: update)
        let link = screen?.displayLink(target: driver, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
        // Cover display pauses and leave a recent sample between 60 Hz frames.
        // Coalesce timer events with nearby display ticks. No backlog accumulates
        // if the main queue is busy, and no callback outlives this task.
        driver.pulse.setEventHandler { [weak driver] in
            MainActor.assumeIsolated {
                guard let driver, driver.lastTick.duration(to: .now) >= .milliseconds(7) else { return }
                driver.advance()
            }
        }
        driver.pulse.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8),
                              leeway: .microseconds(250))
        driver.pulse.activate()
        driver.advance()
        defer {
            driver.update = nil
            driver.pulse.cancel()
            link?.invalidate()
            done.finish()
        }
        for await _ in events {}
    }
}

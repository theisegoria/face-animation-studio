import AppKit

/// A real run loop exercises cancellation and restart without an audio device,
/// a document window, or a requirement for a display in the test environment.
@main struct PlaybackDisplayChecks {
    @MainActor final class Counter {
        var count = 0
        var latest = 0.0
    }

    @MainActor static func main() async throws {
        let timeout = Task.detached {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            fatalError("Timed out while checking the playback driver")
        }
        defer { timeout.cancel() }
        // An actual AVAudioPlayer seek briefly reported 0.894583 s after 0.9 s.
        // Do not leave the selected range or discard a later deliberate seek.
        var timestamps = [0.9, 0.894583, 0.918, .nan, 0.915, 1.1].makeIterator()
        var positions = [Double]()
        await PlaybackDisplayLink.play(on: nil, from: 0.9, through: 1,
            position: { timestamps.next() ?? 2 }) { positions.append($0) }
        precondition(positions == [0.9, 0.9, 0.918, 0.918, 0.918, 1])
        positions.removeAll()
        await PlaybackDisplayLink.play(on: nil, from: 0.12, through: 0.13,
            position: { positions.isEmpty ? 0.11 : 0.15 }) { positions.append($0) }
        precondition(positions == [0.12, 0.13])
        let hidden = Counter()
        await PlaybackDisplayLink.run(on: nil) {
            hidden.count += 1
            return hidden.count < 4
        }
        precondition(hidden.count == 4)
        let cancelled = Task { @MainActor in
            await PlaybackDisplayLink.run(on: nil) { fatalError("A cancelled task restarted playback") }
        }
        cancelled.cancel()
        await cancelled.value

        let first = Counter()
        let session = Task { @MainActor in
            let start = ContinuousClock.now
            await PlaybackDisplayLink.run(on: NSScreen.main) {
                first.count += 1
                let delta = start.duration(to: .now).components
                first.latest = Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
                return true
            }
        }
        while first.count < 3 {
            try await Task.sleep(for: .milliseconds(5))
        }
        session.cancel()
        await session.value
        let stopped = first.count
        let position = first.latest
        precondition(position > 0)
        let next = Counter()
        await PlaybackDisplayLink.run(on: NSScreen.main) {
            next.count += 1
            return next.count < 4
        }
        try await Task.sleep(for: .milliseconds(35))
        precondition(first.count == stopped && first.latest == position)
        precondition(next.count == 4 && hidden.count == 4)
        print("Playback stopped cleanly at the end of the range and on cancellation. Restart was independent.")
    }
}

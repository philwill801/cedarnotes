import Foundation

/// Clock and audio meter are independent of the transcription engine and call detection.
enum AutoStopPolicy {
    static let silenceLimit: TimeInterval = 15 * 60
    static let noSpeechWarning: TimeInterval = 90

    static func shouldStopForQuiet(since: TimeInterval, now: TimeInterval) -> Bool {
        now - since >= silenceLimit
    }

    static func shouldWarnNoCapture(startedAt: TimeInterval, heardAudio: Bool, now: TimeInterval, alreadyWarned: Bool) -> Bool {
        !alreadyWarned && !heardAudio && now - startedAt >= noSpeechWarning
    }

    static func tests() -> [(String, Bool)] {
        return [
            ("14:59 quiet keeps recording", !shouldStopForQuiet(since: 0, now: 899.9)),
            ("15 minutes quiet stops", shouldStopForQuiet(since: 0, now: 900)),
            ("Capture activity resets the clock", !shouldStopForQuiet(since: 850, now: 1000)),
            ("Warns after 90s with no capture", shouldWarnNoCapture(startedAt: 20, heardAudio: false, now: 110, alreadyWarned: false)),
            ("No warning at 60s", !shouldWarnNoCapture(startedAt: 1, heardAudio: false, now: 61, alreadyWarned: false)),
            ("No warning once any channel had audio", !shouldWarnNoCapture(startedAt: 1, heardAudio: true, now: 200, alreadyWarned: false)),
            ("Warns only once", !shouldWarnNoCapture(startedAt: 1, heardAudio: false, now: 200, alreadyWarned: true)),
        ] + RecordingActivity.tests()
    }
}

/// One non-retaining meter per recording. Use short RMS blocks plus minimum
/// active time so a single click cannot keep a silent recording alive. This is
/// audible activity detection, not a speech classifier; music can count as audio.
final class RecordingActivity: @unchecked Sendable {
    enum Channel: Hashable { case mic, system }
    struct Snapshot { let started: TimeInterval; let lastActivity: TimeInterval? }
    private struct Meter {
        var energy: Double = 0
        var frames = 0
        var consecutive = 0
        var lastBuffer: TimeInterval?
    }
    private let lock = NSLock()
    private let started: TimeInterval
    private var lastActivity: TimeInterval?
    private var channels: [Channel: Meter] = [:]
    private let blockFrames = 320 // 20 ms at the capture converter's 16 kHz.
    private let thresholdSquared = 0.000064 // -42 dBFS, approximately.
    init(started: TimeInterval) { self.started = started }

    func observe(_ samples: UnsafeBufferPointer<Float>, channel: Channel, now: TimeInterval) {
        guard !samples.isEmpty, now >= started else { return }
        lock.lock()
        defer { lock.unlock() }
        var meter = channels[channel] ?? Meter()
        if let previous = meter.lastBuffer, now - previous > 0.5 { meter = Meter() }
        meter.lastBuffer = now
        for sample in samples {
            let x = sample.isFinite ? Double(min(1, max(-1, sample))) : 0
            meter.energy += x * x
            meter.frames += 1
            if meter.frames == blockFrames {
                if meter.energy / Double(blockFrames) >= thresholdSquared {
                    meter.consecutive = min(3, meter.consecutive + 1)
                    if meter.consecutive == 3 { lastActivity = max(lastActivity ?? started, now) }
                } else { meter.consecutive = 0 }
                meter.frames = 0
                meter.energy = 0
            }
        }
        channels[channel] = meter
    }

    func clearPartialAudio() {
        lock.lock()
        channels.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(started: started, lastActivity: lastActivity)
    }

    static func tests() -> [(String, Bool)] {
        let d = RecordingActivity(started: 10)
        func add(_ values: [Float], _ channel: Channel, _ now: TimeInterval) {
            values.withUnsafeBufferPointer { d.observe($0, channel: channel, now: now) }
        }
        add(Array(repeating: 0.002, count: 3000), .mic, 12)
        var click = Array(repeating: Float(0), count: 1920); click[322] = 1
        add(click, .system, 13)
        let ignoresNoiseAndClick = d.snapshot().lastActivity == nil
        add(Array(repeating: 0.02, count: 640), .mic, 14)
        add(Array(repeating: 0.02, count: 320), .system, 14)
        let independent = d.snapshot().lastActivity == nil
        add(Array(repeating: 0.02, count: 320), .mic, 14.1)
        let micWorks = d.snapshot().lastActivity == 14.1
        add(Array(repeating: 0.03, count: 960), .system, 14.2)
        let systemWorks = d.snapshot().lastActivity == 14.2
        d.clearPartialAudio()
        add(Array(repeating: 0.03, count: 320), .system, 14.4)
        let pauseReset = d.snapshot().lastActivity == 14.2
        add(Array(repeating: 0.03, count: 640), .system, 18)
        let gapReset = d.snapshot().lastActivity == 14.2
        return [("Meter ignores quiet background and a single click", ignoresNoiseAndClick),
                ("Meter does not combine isolated activity across channels", independent),
                ("Meter observes actual microphone energy", micWorks),
                ("Meter observes actual system audio energy", systemWorks),
                ("Meter clears incomplete activity during pause", pauseReset),
                ("Meter clears incomplete activity across capture gaps", gapReset)]
    }
}

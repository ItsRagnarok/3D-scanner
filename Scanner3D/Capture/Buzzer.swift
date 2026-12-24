import AVFoundation
import CoreHaptics
import ScanCore

/// Speaks to the hand (and, if wanted, the ear) while the eyes are on the subject. Works like a parking sensor.
@MainActor
final class Buzzer {
    var vibrates = true
    var beeps = false { didSet { if beeps, !oldValue { try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers) } } }

    private var engine: CHHapticEngine?
    private var sounds: [String: AVAudioPlayer] = [:]

    func play(_ b: Pulse.Beat) {
        if vibrates { tap(b) }
        if beeps { sound(b) }
    }

    func stop() { engine?.stop(); engine = nil }

    private func tap(_ b: Pulse.Beat) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        func hit(_ strength: Float, _ sharp: Float, at: Double = 0, long: Double = 0) -> CHHapticEvent {
            let p = [CHHapticEventParameter(parameterID: .hapticIntensity, value: strength), CHHapticEventParameter(parameterID: .hapticSharpness, value: sharp)]
            return long > 0 ? CHHapticEvent(eventType: .hapticContinuous, parameters: p, relativeTime: at, duration: long) : CHHapticEvent(eventType: .hapticTransient, parameters: p, relativeTime: at)
        }
        let events: [CHHapticEvent]
        switch b {
        case .near(let k): events = [hit(0.65 + 0.35 * k, 1)]
        case .far: events = [hit(0.5, 0.15, long: 0.16)]
        case .arrived: events = [hit(1, 0.45)]
        case .tooFast: events = [hit(0.8, 0.7), hit(0.8, 0.7, at: 0.09), hit(0.8, 0.7, at: 0.18)]
        }
        do {
            if engine == nil {
                let e = try CHHapticEngine()
                e.playsHapticsOnly = true
                e.isAutoShutdownEnabled = true
                // The system may take the engine away (a call, another app): start afresh next time.
                e.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.engine = nil } }
                e.resetHandler = { [weak self] in Task { @MainActor in self?.engine = nil } }
                engine = e
            }
            try engine!.start()
            try engine!.makePlayer(with: CHHapticPattern(events: events, parameters: [])).start(atTime: CHHapticTimeImmediate)
        } catch { engine = nil }
    }

    private func sound(_ b: Pulse.Beat) {
        let (name, tone, length): (String, Double, Double)
        switch b {
        case .near: (name, tone, length) = ("near", 1250, 0.05)
        case .far: (name, tone, length) = ("far", 420, 0.16)
        case .arrived: (name, tone, length) = ("arrived", 880, 0.18)
        case .tooFast: (name, tone, length) = ("fast", 700, 0.25)
        }
        if sounds[name] == nil { sounds[name] = try? AVAudioPlayer(data: Self.wav(tone, length, broken: name == "fast")) }
        sounds[name]?.currentTime = 0
        sounds[name]?.play()
    }

    /// A short soft tone; no sound files needed.
    private static func wav(_ tone: Double, _ length: Double, broken: Bool) -> Data {
        let rate = 22_050, n = Int(Double(rate) * length)
        var d = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        add(UInt32(36 + n * 2)); d.append(contentsOf: "WAVEfmt ".utf8); add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        d.append(contentsOf: "data".utf8); add(UInt32(n * 2))
        for i in 0..<n {
            let t = Double(i) / Double(rate), fade = min(1, t / 0.004, (length - t) / 0.02), gate = broken && Int(t / 0.05) % 2 == 1 ? 0.0 : 1
            add(Int16(sin(2 * .pi * tone * t) * max(0, fade) * gate * 14_000))
        }
        return d
    }
}

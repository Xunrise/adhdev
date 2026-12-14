import AVFoundation
import ADHDevCore

/// Small real-time synth, no asset files.
/// One-shot voices (bell tones, noise clicks, pitch-dropping thunks) are queued with `add`;
/// one continuous voice, the drag "grind", follows the slider through `drag`.
/// The named sounds below are the app's whole sound vocabulary; later screens reuse them.
enum Sound {
    enum Kind { case bell, click, thunk }
    struct Voice {
        let kind: Kind, f: Double, start: Double, dur: Double, amp: Double
    }

    // MARK: engine

    private final class Synth: @unchecked Sendable {
        let engine = AVAudioEngine()
        let lock = NSLock()
        var voices: [Voice] = []
        var t = 0.0
        let sr = 44_100.0
        // Continuous drag voice: targets are set from the UI and smoothed per sample.
        var dragGain = 0.0, dragFreq = 60.0, curGain = 0.0, curFreq = 60.0, phase = 0.0, lp = 0.0
        var rng: UInt32 = 0x9E37_79B9

        func noise() -> Double {
            rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
            return Double(rng) / Double(UInt32.max) * 2 - 1
        }

        init() {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
            let src = AVAudioSourceNode(format: fmt) { [self] _, _, frames, abl in
                let out = UnsafeMutableAudioBufferListPointer(abl)[0].mData!.assumingMemoryBound(to: Float.self)
                lock.lock(); defer { lock.unlock() }
                for i in 0..<Int(frames) {
                    var s = 0.0
                    for v in voices where t >= v.start && t < v.start + v.dur { s += sample(v) }
                    curGain += (dragGain - curGain) * 0.0015
                    curFreq += (dragFreq - curFreq) * 0.002
                    if curGain > 0.0005 {
                        phase += 2 * .pi * curFreq / sr
                        lp += (noise() - lp) * 0.05
                        let tone = sin(phase) + 0.35 * sin(2 * phase) + 0.18 * sin(3 * phase + 0.3)
                        s += (tone * 0.7 + lp * 2.4) * curGain * 0.16
                    }
                    out[i] = Float(tanh(s))
                    t += 1 / sr
                }
                voices.removeAll { t > $0.start + $0.dur }
                return noErr
            }
            engine.attach(src)
            engine.connect(src, to: engine.mainMixerNode, format: fmt)
            try? engine.start()
        }

        func sample(_ v: Voice) -> Double {
            let a = t - v.start
            switch v.kind {
            case .bell:
                let env = min(1, a * 400) * exp(-a * 5 / v.dur)
                return (sin(2 * .pi * v.f * a) * 0.7 + sin(4 * .pi * v.f * a) * 0.2 + sin(2 * .pi * 3.01 * v.f * a) * 0.1) * env * v.amp * 0.22
            case .click:
                return (noise() * exp(-a * 500) * 0.6 + sin(2 * .pi * v.f * a) * exp(-a * 160) * 0.4) * v.amp * 0.3
            case .thunk:
                // Sine sweeping down from 4f to f, plus a noise transient.
                let ph = 2 * .pi * (v.f * a + v.f * 3 * (1 - exp(-a * 30)) / 30)
                return (sin(ph) * exp(-a * 9) + noise() * exp(-a * 80) * 0.35) * v.amp * 0.5
            }
        }
    }

    private static let synth = Synth()  // lazy: the engine starts with the first sound

    /// Queues voices at the user's volume for `id` (master x group x sound); silent when any of them is off.
    static func add(_ id: SoundID, _ new: [Voice]) {
        let gain = Prefs.gain(id)
        guard gain > 0 else { return }
        let s = synth
        s.lock.lock(); defer { s.lock.unlock() }
        s.voices += new.map { Voice(kind: $0.kind, f: $0.f, start: s.t + $0.start, dur: $0.dur, amp: $0.amp * gain) }
    }

    /// ⌘M: flips the master switch (the one in Settings) and says so. Clicks when the sound comes back.
    static func toggleMaster() -> Flash {
        let key = Prefs.onKey(Prefs.masterKey)
        let on = !Prefs.level(Prefs.masterKey).on
        UserDefaults.standard.set(on, forKey: key)
        if on { click() }
        return on ? Flash(symbol: "speaker.wave.2.fill", text: "Sound on") : Flash(symbol: "speaker.slash.fill", text: "Muted")
    }

    /// A representative call per sound, for the settings screen's ▶ buttons.
    static func preview(_ id: SoundID) {
        switch id {
        case .hover: hover()
        case .press: press()
        case .click: click()
        case .relief: relief()
        case .nope: release(0.4)
        case .scrub: scrub(0.6)
        case .grab: grab()
        case .grind:
            drag(0.6)
            Task { try? await Task.sleep(for: .milliseconds(500)); drag(nil) }
        case .detent, .countdown, .roundTick: tick(id, 0.5)
        case .breakaway: breakaway()
        case .slam: slam()
        case .done: done(combo: 1)
        case .undo: undo()
        case .start: start()
        case .levelUp: levelUp()
        case .type: type(5)
        case .backspace: backspace()
        case .volley: volley(8, gap: Tuning.Battle.letterGap, flight: Tuning.Battle.flight)
        case .attack: attack()
        case .blips: blips(40, rate: Tuning.Battle.revealRate, after: 0)
        case .victory: victory()
        case .focusDone: focusDone()
        }
    }

    static func note(_ semis: Double) -> Double { 440 * pow(2, semis / 12) }

    /// Bell notes as (semitones from A4, delay s, duration s).
    static func play(_ id: SoundID, _ notes: [(Double, Double, Double)]) {
        add(id, notes.map { Voice(kind: .bell, f: note($0.0), start: $0.1, dur: $0.2, amp: 1) })
    }

    // MARK: UI

    private nonisolated(unsafe) static var lastHover = 0.0
    /// Soft high tick; rate-limited so sweeping the mouse across a grid doesn't buzz.
    static func hover(_ pitch: Double = 0) {
        let now = Date().timeIntervalSince1970
        guard now - lastHover > 0.035 else { return }
        lastHover = now
        add(.hover, [Voice(kind: .click, f: 2400 + 800 * pitch, start: 0, dur: 0.03, amp: 0.18)])
    }
    static func press() {
        add(.press, [Voice(kind: .thunk, f: 70, start: 0, dur: 0.12, amp: 0.35), Voice(kind: .click, f: 400, start: 0, dur: 0.03, amp: 0.4)])
    }
    static func click() {
        add(.click, [Voice(kind: .bell, f: note(15), start: 0, dur: 0.12, amp: 0.45), Voice(kind: .bell, f: note(22), start: 0.035, dur: 0.16, amp: 0.3)])
    }
    /// Release after a charge: bright rising arpeggio with an airy top.
    static func relief() {
        play(.relief, [(10, 0, 0.18), (15, 0.035, 0.22), (22, 0.07, 0.4)])
        add(.relief, [Voice(kind: .click, f: 3200, start: 0, dur: 0.04, amp: 0.5), Voice(kind: .thunk, f: 90, start: 0, dur: 0.18, amp: 0.3)])
    }

    // MARK: battle

    /// Keystroke: bright tick, pitch climbs with sentence length.
    static func type(_ n: Int) {
        add(.type, [Voice(kind: .click, f: 1800 + Double(n % 24) * 60, start: 0, dur: 0.03, amp: 0.35), Voice(kind: .bell, f: note(Double(12 + n % 12)), start: 0, dur: 0.05, amp: 0.15)]) }
    static func backspace() {
        add(.backspace, [Voice(kind: .click, f: 500, start: 0, dur: 0.03, amp: 0.3)]) }
    /// One volley: a rising pew per letter plus a hit when each lands.
    static func volley(_ n: Int, gap: Double, flight: Double, wordStarts: [Int] = []) {
        var v: [Voice] = []
        for i in 0..<min(n, 60) {
            let d = Double(i) * gap
            v.append(Voice(kind: .bell, f: note(Double(14 + (i * 5) % 12)), start: d, dur: 0.07, amp: 0.25))
            v.append(Voice(kind: .thunk, f: 55 + Double(i % 5) * 6, start: d + flight, dur: 0.12, amp: 0.35))
            v.append(Voice(kind: .click, f: 2600, start: d + flight, dur: 0.02, amp: 0.4))
        }
        add(.volley, v)
    }
    /// A boss that needs you.
    static func needsYou() { attack() }
    static func attack() {
        add(.attack, [Voice(kind: .thunk, f: 40, start: 0.3, dur: 0.6, amp: 1.2), Voice(kind: .bell, f: note(-2), start: 0, dur: 0.3, amp: 0.4), Voice(kind: .bell, f: note(-9), start: 0.12, dur: 0.4, amp: 0.4)]) }
    /// Typewriter blips for a revealed message of n characters at `rate` chars/s.
    static func blips(_ n: Int, rate: Double, after: Double) {
        add(.blips, (0..<min(n / 2, 140)).map { Voice(kind: .bell, f: note(Double(-2 + ($0 * 7) % 5)), start: after + Double($0 * 2) / rate, dur: 0.035, amp: 0.18) })
    }
    static func victory() {
        add(.victory, [Voice(kind: .thunk, f: 30, start: 0, dur: 1.2, amp: 1.4)])
        play(.victory, [(3, 0.2, 0.4), (7, 0.32, 0.4), (10, 0.44, 0.4), (15, 0.56, 0.5), (19, 0.68, 0.6), (22, 0.8, 0.6), (27, 0.92, 1.4)])
    }
    /// Chart scrub tick, pitched by the hovered value (0...1).
    static func scrub(_ p: Double) { add(.scrub, [Voice(kind: .bell, f: note(-5 + 24 * p), start: 0, dur: 0.08, amp: 0.25)]) }

    // MARK: slider

    static func grab() {
        add(.grab, [Voice(kind: .click, f: 120, start: 0, dur: 0.06, amp: 0.8), Voice(kind: .thunk, f: 60, start: 0, dur: 0.15, amp: 0.25)]) }
    /// The grind follows hold progress (0...1); nil stops it.
    static func drag(_ progress: Double?) {
        let s = synth
        s.lock.lock(); defer { s.lock.unlock() }
        let physics = HoldCharge()
        s.dragGain = progress.map { physics.grindGain(progress: $0) * Prefs.gain(.grind) } ?? 0
        s.dragFreq = physics.grindFrequency(progress: progress ?? 0)
    }
    static func tick(_ id: SoundID, _ p: Double) {
        add(id, [Voice(kind: .click, f: 500 + 900 * p, start: 0, dur: 0.06, amp: 0.6 + 0.5 * p)]) }
    static func breakaway() {
        add(.breakaway, [Voice(kind: .thunk, f: 45, start: 0, dur: 0.25, amp: 0.6), Voice(kind: .click, f: 300, start: 0, dur: 0.05, amp: 0.8)]) }
    static func slam() {
        add(.slam, [Voice(kind: .thunk, f: 36, start: 0, dur: 0.7, amp: 1.3), Voice(kind: .click, f: 2600, start: 0, dur: 0.04, amp: 1)]) }
    /// Released early ("nope"); heavier the further it was pulled.
    static func release(_ p: Double) {
        add(.nope, [Voice(kind: .thunk, f: 70, start: 0.12, dur: 0.3, amp: 0.3 + 0.3 * p),
             Voice(kind: .bell, f: note(-12 + 7 * p), start: 0, dur: 0.15, amp: 0.4),
             Voice(kind: .bell, f: note(-17 + 7 * p), start: 0.07, dur: 0.2, amp: 0.4)])
    }

    // MARK: feedback

    /// Rising pentatonic chord: each combo step climbs the scale.
    static func done(combo: Int) {
        let scale = [0.0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24]
        let b = scale[max(0, min(combo - 1, scale.count - 1))]
        play(.done, [(b + 3, 0, 0.5), (b + 7, 0.05, 0.6), (b + 10, 0.1, 0.7), (b + 15, 0.16, 1.1)])
    }
    /// Undo: the completion chord played backwards, falling, with a soft thud.
    static func undo() {
        play(.undo, [(15, 0, 0.25), (10, 0.06, 0.25), (7, 0.12, 0.3), (3, 0.18, 0.5)])
        add(.undo, [Voice(kind: .thunk, f: 50, start: 0.2, dur: 0.3, amp: 0.4)])
    }
    static func start() { play(.start, [(-5, 0, 0.2), (2, 0.08, 0.3)]) }
    static func focusDone() { play(.focusDone, [(3, 0, 0.3), (7, 0.1, 0.3), (10, 0.2, 0.3), (15, 0.3, 0.8)]) }
    static func levelUp() { play(.levelUp, [(3, 0, 0.5), (7, 0, 0.5), (10, 0, 0.5), (15, 0.25, 1.2), (19, 0.25, 1.2), (22, 0.25, 1.2)]) }
}

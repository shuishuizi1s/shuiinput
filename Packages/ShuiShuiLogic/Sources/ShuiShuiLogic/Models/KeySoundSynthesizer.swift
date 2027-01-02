import Foundation

/// Distinguishes character, backspace, and space/modifier key acoustic samples.
public enum KeySoundRole: Int, CaseIterable, Sendable {
    case character
    case delete
    case modifier
}

/// Shared catalog for real recorded key-click samples (`.caf`) bundled inside
/// `ShuiShuiLogic`, used identically by the iOS keyboard extension and the
/// container app settings preview.
public enum KeySoundCatalog {
    /// Number of distinct character-key variants per sample bank so rapid typing
    /// sounds organic rather than repetitive.
    public static let characterVariantCount = 4

    /// Maps user volume preference (`0.1...1.0`) to `AVAudioSourceNode` / mixer gain.
    /// Tuned for `.ambient` audio sessions on iPhone micro-speakers so full volume
    /// is crisp and unmistakably loud while lower steps remain smoothly graded.
    public static func outputGain(forVolume volume: Double) -> Float {
        let clamped = min(1.0, max(0.0, volume))
        guard clamped > 0.001 else { return 0 }
        // 0.1 -> ~0.32, 0.5 -> ~0.92, 0.7 -> ~1.22, 1.0 -> 1.65
        return Float(0.20 + pow(clamped, 0.85) * 1.45)
    }

    /// Returns bundled `.caf` sample URLs for the given preset style and key role.
    public static func sampleURLs(style: KeySoundStyle, role: KeySoundRole) -> [URL] {
        let prefix = style.sampleBankPrefix
        let names: [String] = switch role {
        case .character:
            (0..<characterVariantCount).map { "\(prefix)_char\($0)" }
        case .delete:
            ["\(prefix)_delete"]
        case .modifier:
            ["\(prefix)_modifier"]
        }
        return names.compactMap { name in
            Bundle.logicResources.url(forResource: name, withExtension: "caf", subdirectory: "KeySounds")
        }
    }
}

/// Pure-Swift 3-band RBJ Biquad Equalizer + pitch shifter for short key-click PCM arrays.
/// Runs offline on the tiny (~1–5 KB) in-memory sample banks whenever the user changes
/// preset or EQ sliders (< 0.15 ms), adding zero runtime audio-thread overhead.
public enum KeySoundDSP {
    private struct Biquad {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double

        func apply(to samples: inout [Float]) {
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            for i in 0..<samples.count {
                let x0 = Double(samples[i])
                let y0 = b0 * x0 + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1
                x1 = x0
                y2 = y1
                y1 = y0
                samples[i] = Float(y0)
            }
        }

        static func lowShelf(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 0.707) -> Biquad {
            let a = pow(10.0, gainDB / 40.0)
            let w0 = 2.0 * Double.pi * freq / sampleRate
            let cosW0 = cos(w0)
            let sinW0 = sin(w0)
            let alpha = sinW0 / (2.0 * q)
            let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

            let b0 = a * ((a + 1.0) - (a - 1.0) * cosW0 + twoSqrtAAlpha)
            let b1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * cosW0)
            let b2 = a * ((a + 1.0) - (a - 1.0) * cosW0 - twoSqrtAAlpha)
            let a0 = (a + 1.0) + (a - 1.0) * cosW0 + twoSqrtAAlpha
            let a1 = -2.0 * ((a - 1.0) + (a + 1.0) * cosW0)
            let a2 = (a + 1.0) + (a - 1.0) * cosW0 - twoSqrtAAlpha
            return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
        }

        static func peaking(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 1.0) -> Biquad {
            let a = pow(10.0, gainDB / 40.0)
            let w0 = 2.0 * Double.pi * freq / sampleRate
            let cosW0 = cos(w0)
            let sinW0 = sin(w0)
            let alpha = sinW0 / (2.0 * q)

            let b0 = 1.0 + alpha * a
            let b1 = -2.0 * cosW0
            let b2 = 1.0 - alpha * a
            let a0 = 1.0 + alpha / a
            let a1 = -2.0 * cosW0
            let a2 = 1.0 - alpha / a
            return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
        }

        static func highShelf(sampleRate: Double, freq: Double, gainDB: Double, q: Double = 0.707) -> Biquad {
            let a = pow(10.0, gainDB / 40.0)
            let w0 = 2.0 * Double.pi * freq / sampleRate
            let cosW0 = cos(w0)
            let sinW0 = sin(w0)
            let alpha = sinW0 / (2.0 * q)
            let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

            let b0 = a * ((a + 1.0) + (a - 1.0) * cosW0 + twoSqrtAAlpha)
            let b1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cosW0)
            let b2 = a * ((a + 1.0) + (a - 1.0) * cosW0 - twoSqrtAAlpha)
            let a0 = (a + 1.0) - (a - 1.0) * cosW0 + twoSqrtAAlpha
            let a1 = 2.0 * ((a - 1.0) - (a + 1.0) * cosW0)
            let a2 = (a + 1.0) - (a - 1.0) * cosW0 - twoSqrtAAlpha
            return Biquad(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
        }
    }

    public static func process(
        _ input: [Float],
        sampleRate: Double,
        eq: KeySoundEQSettings
    ) -> [Float] {
        guard !input.isEmpty else { return [] }
        guard !eq.isFlat else { return input }

        let sr = max(8_000, sampleRate)
        var out: [Float]

        // 1. Pitch shift via linear-interpolated resampling.
        if abs(eq.pitchSemitones) >= 0.01 {
            let rate = pow(2.0, eq.pitchSemitones / 12.0)
            let newCount = max(64, Int((Double(input.count) / rate).rounded()))
            out = [Float](repeating: 0, count: newCount)
            let maxIdx = input.count - 1
            for i in 0..<newCount {
                let pos = Double(i) * rate
                let idx = Int(pos)
                if idx >= maxIdx {
                    out[i] = input[maxIdx]
                } else {
                    let frac = Float(pos - Double(idx))
                    out[i] = input[idx] * (1.0 - frac) + input[idx + 1] * frac
                }
            }
        } else {
            out = input
        }

        // 2. 3-band RBJ Biquad EQ (Bass 250 Hz, Mid 1.2 kHz, Treble 3.6 kHz).
        if abs(eq.bassDB) >= 0.01 {
            Biquad.lowShelf(sampleRate: sr, freq: 250.0, gainDB: eq.bassDB).apply(to: &out)
        }
        if abs(eq.midDB) >= 0.01 {
            Biquad.peaking(sampleRate: sr, freq: 1_200.0, gainDB: eq.midDB).apply(to: &out)
        }
        if abs(eq.trebleDB) >= 0.01 {
            Biquad.highShelf(sampleRate: sr, freq: 3_600.0, gainDB: eq.trebleDB).apply(to: &out)
        }

        // 3. Guard buffer ends against click and prevent digital clipping when boosting EQ.
        let count = out.count
        let fadeIn = min(8, count)
        for i in 0..<fadeIn {
            out[i] *= Float(i) / Float(fadeIn)
        }
        let fadeOut = min(160, count / 3)
        for i in 0..<fadeOut {
            out[count - 1 - i] *= Float(i) / Float(fadeOut)
        }

        var peak: Float = 0
        for s in out {
            let a = abs(s)
            if a > peak { peak = a }
        }
        if peak > 0.98 {
            let scale: Float = 0.98 / peak
            for i in 0..<count {
                out[i] *= scale
            }
        }
        return out
    }
}

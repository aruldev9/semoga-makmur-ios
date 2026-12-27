import Foundation
import AVFoundation
import AudioToolbox

/// Pengelola suara notifikasi khas app native iOS (v1.1.113).
/// Nada disintesis langsung menjadi data WAV PCM di memori sehingga tidak memerlukan
/// file audio eksternal, langsung responsif, dan dapat dipilih pengguna dari Profil.
final class NativeSoundManager {
    static let shared = NativeSoundManager()

    private let enabledKey = "wms_notif_sound_enabled"
    private let toneKey = "wms_notif_sound_tone"

    private var activePlayer: AVAudioPlayer?
    private var cachedPlayers: [String: AVAudioPlayer] = [:]

    private init() {}

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    var selectedTone: String {
        get {
            let val = UserDefaults.standard.string(forKey: toneKey) ?? "default"
            return val.isEmpty ? "default" : val
        }
        set {
            UserDefaults.standard.set(newValue, forKey: toneKey)
        }
    }

    func currentSettings() -> [String: Any] {
        [
            "enabled": isEnabled,
            "tone": selectedTone
        ]
    }

    func updateSettings(enabled: Bool?, tone: String?) {
        if let enabled = enabled { isEnabled = enabled }
        if let tone = tone, !tone.isEmpty { selectedTone = tone }
    }

    /// Putar nada notifikasi aktif (menghormati toggle enabled & opsi silent).
    func playActive() {
        guard isEnabled else { return }
        let tone = selectedTone
        guard tone != "silent" else { return }
        play(tone: tone)
    }

    /// Putar preview nada tertentu (selalu bunyi kecuali 'silent').
    func play(tone: String) {
        let key = tone.isEmpty ? "default" : tone.lowercased()
        guard key != "silent" else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            do {
                try AVAudioSession.sharedInstance().setCategory(
                    .playback, mode: .default, options: [.mixWithOthers]
                )
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {}

            let player = self.cachedPlayers[key] ?? self.makePlayer(for: key)
            if let player = player {
                self.cachedPlayers[key] = player
                self.activePlayer = player
                player.currentTime = 0
                player.prepareToPlay()
                player.play()
            } else {
                AudioServicesPlaySystemSound(1057)
            }
        }
    }

    // MARK: - Sintesis Nada WAV PCM
    private func makePlayer(for tone: String) -> AVAudioPlayer? {
        let sampleRate: Double = 44100
        let segments: [(freq: Double, start: Double, duration: Double, amp: Double)]
        switch tone {
        case "chime":
            segments = [
                (1046.50, 0.00, 0.22, 0.42), // C6
                (1567.98, 0.14, 0.34, 0.45)  // G6
            ]
        case "pop":
            segments = [
                (520.0, 0.00, 0.07, 0.48),
                (780.0, 0.04, 0.09, 0.40)
            ]
        case "ding":
            segments = [
                (1318.51, 0.00, 0.42, 0.50), // E6
                (2637.02, 0.00, 0.24, 0.18)  // E7 shimmer
            ]
        case "alert":
            segments = [
                (880.0, 0.00, 0.11, 0.48),
                (880.0, 0.16, 0.14, 0.50)
            ]
        default: // "default" — Klasik Beep
            segments = [
                (1174.66, 0.00, 0.18, 0.45)  // D6
            ]
        }

        let totalDuration = segments.map { $0.start + $0.duration }.max() ?? 0.25
        let totalSamples = Int(sampleRate * totalDuration)
        guard totalSamples > 0 else { return nil }

        var samples = [Double](repeating: 0.0, count: totalSamples)
        for seg in segments {
            let startIdx = Int(seg.start * sampleRate)
            let count = Int(seg.duration * sampleRate)
            for i in 0..<count {
                let idx = startIdx + i
                if idx >= totalSamples { break }
                let t = Double(i) / sampleRate
                let attack = min(1.0, t / 0.008)
                let decay = exp(-t / (seg.duration * 0.42))
                samples[idx] += sin(2.0 * .pi * seg.freq * t) * seg.amp * attack * decay
            }
        }

        var pcm = Data(capacity: totalSamples * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var int16 = Int16(clamped * 32767.0).littleEndian
            withUnsafeBytes(of: &int16) { pcm.append(contentsOf: $0) }
        }

        let wav = Self.wrapWAVHeader(pcm: pcm, sampleRate: UInt32(sampleRate), channels: 1, bitsPerSample: 16)
        return try? AVAudioPlayer(data: wav)
    }

    private static func wrapWAVHeader(pcm: Data, sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) -> Data {
        var header = Data()
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm.count)
        let chunkSize = 36 + dataSize

        header.append("RIFF".data(using: .ascii)!)
        header.append(le(chunkSize))
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        header.append(le(UInt32(16)))
        header.append(le(UInt16(1))) // PCM
        header.append(le(channels))
        header.append(le(sampleRate))
        header.append(le(byteRate))
        header.append(le(blockAlign))
        header.append(le(bitsPerSample))
        header.append("data".data(using: .ascii)!)
        header.append(le(dataSize))
        header.append(pcm)
        return header
    }

    private static func le<T: FixedWidthInteger>(_ value: T) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: MemoryLayout<T>.size)
    }
}

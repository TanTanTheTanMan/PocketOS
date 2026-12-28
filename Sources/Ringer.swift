import AVFoundation

/// Makes this iPhone beep when Pocket is looking for it, also on silent. Stops after a minute, from Pocket, or when you open the app.
final class Ringer {
    private var player: AVAudioPlayer?

    func ring(_ on: Bool) {
        player?.stop()
        player = nil
        guard on else { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); return }
        // Mixing is what lets an app in the background start a sound.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers, .duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: Self.beeps())
        player?.numberOfLoops = 59
        player?.play()
        let mine = player
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in if let self, self.player === mine { self.ring(false) } }
    }

    /// One second: three short high beeps and a pause, as a WAV file.
    static func beeps() -> Data {
        let rate = 22050
        var samples = Data(capacity: rate * 2)
        for i in 0..<rate {
            let t = Double(i) / Double(rate), slot = t.truncatingRemainder(dividingBy: 0.2)
            let loud = t < 0.6 && slot < 0.13 ? min(1, min(slot, 0.13 - slot) * 200) : 0
            let v = Int16(loud * 32000 * (sin(2 * .pi * 2600 * t) > 0 ? 0.9 : -0.9))
            withUnsafeBytes(of: v.littleEndian) { samples.append(contentsOf: $0) }
        }
        var d = Data()
        func put(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + samples.count); put("WAVEfmt "); put32(16); put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        put("data"); put32(samples.count)
        return d + samples
    }
}

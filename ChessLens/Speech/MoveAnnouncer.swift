import AVFoundation
import Foundation

/// Natural-sounding voice instructions using the best installed English voice
/// (Premium → Enhanced → default). Supports replay and mute.
final class MoveAnnouncer: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private(set) var lastText: String?
    var isMuted = false {
        didSet { if isMuted { synth.stopSpeaking(at: .immediate) } }
    }
    var rate: Float = 0.5   // AVSpeechUtterance rate scale 0…1
    var voiceIdentifier: String?

    override init() {
        super.init()
        synth.delegate = self
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .mixWithOthers])
    }

    static var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    private var voice: AVSpeechSynthesisVoice? {
        if let id = voiceIdentifier, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        let local = Locale.current.language.languageCode?.identifier == "en" ? Locale.current.identifier.replacingOccurrences(of: "_", with: "-") : "en-US"
        let voices = Self.availableVoices
        return voices.first { $0.language == local && $0.quality == .premium }
            ?? voices.first { $0.language == local && $0.quality == .enhanced }
            ?? voices.first { $0.quality == .premium }
            ?? voices.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    func announce(_ text: String) {
        lastText = text
        speak(text)
    }

    func replay() {
        guard let t = lastText else { return }
        speak(t, force: true)
    }

    private func speak(_ text: String, force: Bool = false) {
        guard !isMuted || force else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = AVSpeechUtteranceMinimumSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate) * rate
        u.pitchMultiplier = 1.0
        u.preUtteranceDelay = 0.05
        synth.speak(u)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

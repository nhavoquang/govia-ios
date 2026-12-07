import AVFoundation
import Foundation

/// Offline Vietnamese & English voice turn-by-turn announcements via AVSpeechSynthesizer.
/// Ducks background music (Spotify, Apple Music, etc.) cleanly over Bluetooth headsets & CarPlay.
final class VoiceGuidance: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    static let shared = VoiceGuidance()
    static let enabledKey = "voiceGuidanceEnabled"

    private let synth = AVSpeechSynthesizer()
    private var announcedFar = Set<Int>()
    private var announcedNear = Set<Int>()
    private var announcedArrival = false
    private var lastOffRouteAt: Date = .distantPast

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if !newValue { stop() }
        }
    }

    private override init() {
        super.init()
        synth.delegate = self
    }

    func reset() {
        announcedFar.removeAll()
        announcedNear.removeAll()
        announcedArrival = false
        lastOffRouteAt = .distantPast
    }

    func stop() {
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
        deactivateSession()
    }

    /// Evaluates current turn progress and speaks at ~300 m and ~60 m without repeating.
    func update(turnIndex: Int, turn: RouteTurn, distanceMeters: Double) {
        guard isEnabled else { return }
        if turn.direction == "arrive" {
            if distanceMeters <= 35 && !announcedArrival {
                announcedArrival = true
                speak(L("Bạn đã đến nơi.", "You have arrived at your destination."))
            }
            return
        }
        if distanceMeters <= 70 && !announcedNear.contains(turnIndex) {
            announcedNear.insert(turnIndex)
            announcedFar.insert(turnIndex)
            speak(phraseNow(for: turn))
        } else if distanceMeters <= 320 && distanceMeters > 110 && !announcedFar.contains(turnIndex) {
            announcedFar.insert(turnIndex)
            let rounded = max(100, Int((distanceMeters / 50.0).rounded()) * 50)
            speak(phraseFar(for: turn, meters: rounded))
        }
    }

    func announceOffRoute() {
        guard isEnabled else { return }
        let now = Date()
        guard now.timeIntervalSince(lastOffRouteAt) > 15 else { return }
        lastOffRouteAt = now
        speak(L("Bạn đang đi lệch đường, đang tìm đường mới.", "Off route, recalculating."))
    }

    // MARK: - Speech Synthesis

    private func speak(_ text: String) {
        guard !text.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)

        if synth.isSpeaking {
            synth.stopSpeaking(at: .word)
        }
        let utterance = AVSpeechUtterance(string: text)
        let langCode = L10n.code == "vi" ? "vi-VN" : "en-US"
        utterance.voice = AVSpeechSynthesisVoice(language: langCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        utterance.volume = 1.0
        synth.speak(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        deactivateSession()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        deactivateSession()
    }

    private func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Natural Turn Phrases

    private func phraseFar(for turn: RouteTurn, meters: Int) -> String {
        let action = actionText(turn.direction)
        if L10n.code == "vi" {
            if turn.street.isEmpty { return "Còn \(meters) mét nữa, \(action)." }
            return "Còn \(meters) mét nữa, \(action) vào \(turn.street)."
        } else {
            if turn.street.isEmpty { return "In \(meters) meters, \(action)." }
            return "In \(meters) meters, \(action) onto \(turn.street)."
        }
    }

    private func phraseNow(for turn: RouteTurn) -> String {
        let action = actionText(turn.direction)
        if L10n.code == "vi" {
            if turn.street.isEmpty { return "\(action.prefix(1).uppercased() + action.dropFirst())." }
            return "\(action.prefix(1).uppercased() + action.dropFirst()) vào \(turn.street)."
        } else {
            if turn.street.isEmpty { return "\(action.prefix(1).uppercased() + action.dropFirst()) now." }
            return "\(action.prefix(1).uppercased() + action.dropFirst()) onto \(turn.street)."
        }
    }

    private func actionText(_ dir: String) -> String {
        switch dir {
        case "left":        return L("rẽ trái", "turn left")
        case "right":       return L("rẽ phải", "turn right")
        case "sharp_left":  return L("rẽ ngoặt trái", "make a sharp left")
        case "sharp_right": return L("rẽ ngoặt phải", "make a sharp right")
        case "uturn":       return L("quay đầu xe", "make a U-turn")
        default:            return L("đi thẳng", "continue straight")
        }
    }
}

import Foundation

/// A NeuTTS voice: a .mtv file plus the transcript and language of the clip it was made from.
/// NeuTTS needs all three to open it.
public struct NeuTTSVoice: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable { case builtIn, cloned }

    /// Built-in voices use their name ("amelia"); cloned voices "cloned-<uuid>".
    public let id: String
    public var name: String
    public let language: String
    public let transcript: String
    public let origin: Origin

    public init(id: String, name: String, language: String, transcript: String, origin: Origin) {
        self.id = id
        self.name = name
        self.language = language
        self.transcript = transcript
        self.origin = origin
    }

    public var fileName: String { "\(id).mtv" }

    public static func newClone(name: String, language: String, transcript: String) -> NeuTTSVoice {
        NeuTTSVoice(id: "cloned-\(UUID().uuidString.lowercased())", name: name, language: language,
                    transcript: transcript, origin: .cloned)
    }
}

public enum NeuTTSVoiceCatalog {
    /// The languages NeuTTS Mini 1 speaks, with display names.
    public static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("de", "German"), ("fr", "French"), ("es", "Spanish"), ("it", "Italian"),
        ("pt", "Portuguese"), ("zh", "Chinese"), ("ja", "Japanese"), ("ko", "Korean"),
    ]

    public static func languageName(_ code: String) -> String {
        languages.first { $0.code == code }?.name ?? code
    }

    /// Parses the `voices.json` that ships with NeuTTS:
    /// `{"amelia": {"language": "en", "transcript": "…"}, …}`. Sorted by language, then name.
    public static func parseBuiltIn(_ data: Data) throws -> [NeuTTSVoice] {
        struct Entry: Decodable { let language: String; let transcript: String }
        let entries = try JSONDecoder().decode([String: Entry].self, from: data)
        return entries.map { key, e in
            NeuTTSVoice(id: key, name: key.prefix(1).uppercased() + key.dropFirst(), language: e.language,
                        transcript: e.transcript, origin: .builtIn)
        }
        .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    /// Something to read aloud when recording a voice, so the transcript is known exactly.
    /// About 7 seconds of speech, the length NeuTTS says sounds most like the speaker.
    public static func recordingPrompt(for language: String) -> String {
        switch language {
        case "de": return "Heute probiere ich eine neue Stimme aus. Sie soll klingen wie ich, wenn ich ruhig und deutlich spreche."
        case "fr": return "Aujourd'hui, j'essaie une nouvelle voix. Elle doit ressembler à la mienne quand je parle calmement."
        case "es": return "Hoy estoy probando una voz nueva. Debería sonar como yo cuando hablo con calma y claridad."
        case "it": return "Oggi provo una voce nuova. Dovrebbe somigliare alla mia quando parlo con calma e chiarezza."
        case "pt": return "Hoje estou testando uma voz nova. Ela deve soar como eu quando falo com calma e clareza."
        default: return "Today I'm trying out a new voice. It should sound like me when I speak calmly and clearly."
        }
    }
}

public enum WAVEncoder {
    /// 16-bit PCM mono WAV. Samples are clamped to [-1, 1].
    public static func pcm16(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(36 + bytes)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for s in samples { append(Int16(max(-1, min(1, s)) * Float(Int16.max))) }
        return data
    }
}

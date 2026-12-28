import AppKit
import SwiftUI
import FluidAudio
import SharedModels

/// "Voice" row for a speaking feature: Read Aloud's voice, or any Kokoro or NeuTTS voice,
/// so recaps, OpenClaw and Draft Editing can each sound like someone else.
struct FeatureVoicePicker: View {
    let feature: SpeakingFeature
    @AppStorage private var stored: String
    @State private var testing = false
    @State private var sound: NSSound?

    init(feature: SpeakingFeature) {
        self.feature = feature
        _stored = AppStorage(wrappedValue: "", feature.voiceKey)
    }

    private var neuVoices: [NeuTTSVoice] { NeuTTSEngine.isDownloaded ? NeuTTSEngine.allVoices() : [] }

    var body: some View {
        HStack {
            Picker("Voice", selection: $stored) {
                Text("Same as Read Aloud").tag("")
                Section("Kokoro") {
                    ForEach(TtsConstants.availableVoices, id: \.self) { v in
                        Text(v).tag(SpeechVoice(engine: .kokoro, id: v).stored)
                    }
                }
                if !neuVoices.isEmpty {
                    Section("NeuTTS") {
                        ForEach(neuVoices) { v in
                            Text("\(v.name) (\(v.language))").tag(SpeechVoice(engine: .neutts, id: v.id).stored)
                        }
                    }
                }
                if !stored.isEmpty, SpeechVoice(stored: stored) == nil || !isListed(stored) {
                    Text("Not available").tag(stored)
                }
            }
            Button {
                testing = true
                Task {
                    defer { testing = false }
                    if let wav = try? await ReadAloudSpeech.synthesize(
                        "Hello! This is how I sound in \(feature.title).", for: feature, kokoroSpeed: 1.0) {
                        sound?.stop()
                        sound = NSSound(data: wav)
                        sound?.play()
                    }
                }
            } label: { Image(systemName: testing ? "hourglass" : "play.circle") }
                .buttonStyle(.borderless)
                .help("Play a sample")
                .disabled(testing)
        }
    }

    private func isListed(_ value: String) -> Bool {
        guard let voice = SpeechVoice(stored: value) else { return false }
        switch voice.engine {
        case .kokoro: return TtsConstants.availableVoices.contains(voice.id)
        case .neutts: return neuVoices.contains { $0.id == voice.id }
        }
    }
}

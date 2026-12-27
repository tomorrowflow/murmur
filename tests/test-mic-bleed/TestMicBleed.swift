import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SharedModels

// How much of this Mac's own playback reaches the mic. Plays a speech clip from another process
// (standing in for a movie) and records the mic meanwhile; transcribe the result to see what leaks:
//
//   swift run TestMicBleed <mode> <playback.wav | -> <out.wav> [seconds]
//   ("-" plays nothing: measure whatever is already playing, e.g. a movie in Safari)
//   swift run TestStreamingDictation <out.wav> --engines offline
//
// modes: plain (current volume), duck=<0...1> (system volume during the take), mute (the output's
//        mute switch, as AudioDucker uses),
//        vpio (Apple voice processing / echo cancellation, least ducking of other audio)
//
// Findings (Dec 2026, MacBook Pro speakers at 69%): at 8%, 3% and 1% volume Parakeet still
// transcribed the playback almost word for word; at 0 it transcribed nothing. vpio removed the
// words but Parakeet made up new ones from the residue.
func outputDevice() -> AudioObjectID {
    var id = AudioObjectID(0); var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id); return id
}
func volume(_ set: Float32? = nil) -> Float32 {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var v: Float32 = 0; var size = UInt32(MemoryLayout<Float32>.size)
    if var s = set { AudioObjectSetPropertyData(outputDevice(), &a, 0, nil, size, &s) }
    AudioObjectGetPropertyData(outputDevice(), &a, 0, nil, &size, &v); return v
}

let args = CommandLine.arguments
let mode = args[1], playback = args[2], out = URL(fileURLWithPath: args[3])
let seconds = args.count > 4 ? Double(args[4])! : 10

let engine = AVAudioEngine()
let input = engine.inputNode
if mode == "vpio" {
    // The output side must exist before voice processing is enabled, or kAUInitialize fails (-10875).
    _ = engine.mainMixerNode
    _ = engine.outputNode
    try input.setVoiceProcessingEnabled(true)
    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
    engine.prepare()
}
let fmt = input.outputFormat(forBus: 0)
var samples: [Float] = []
let lock = NSLock()
input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { buf, _ in
    let p = buf.floatChannelData![0]
    lock.lock(); samples.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(buf.frameLength))); lock.unlock()
}
let saved = volume()
if mode.hasPrefix("duck=") { _ = volume(Float32(mode.dropFirst(5))!) }
func mute(_ on: Bool) {
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = on ? 1 : 0
    AudioObjectSetPropertyData(outputDevice(), &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
}
if mode == "mute" { mute(true) }
try engine.start()
Thread.sleep(forTimeInterval: 0.5)
let volDuring = volume()
if playback == "-" {
    Thread.sleep(forTimeInterval: seconds)
} else {
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = ["-t", String(seconds), playback]
    try player.run()
    player.waitUntilExit()
}
engine.stop()
if mode == "mute" { mute(false) }
_ = volume(saved)
lock.lock(); let clip = samples; lock.unlock()
let rms = sqrt(clip.reduce(0) { $0 + $1 * $1 } / Float(max(clip.count, 1)))
try WAVEncoder.pcm16(clip, sampleRate: Int(fmt.sampleRate)).write(to: out)
print(String(format: "%@: %d Hz, %d ch, volume during %.2f (restored %.2f), mic RMS %.4f (%.1f dBFS)",
             mode, Int(fmt.sampleRate), Int(fmt.channelCount), volDuring, volume(), rms, 20 * log10(max(rms, 1e-6))))

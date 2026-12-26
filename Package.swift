// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Murmur",
    platforms: [
        .macOS("14.4")
    ],
    products: [
        .executable(
            name: "Murmur",
            targets: ["Murmur"]),
        .executable(
            name: "TestDownload",
            targets: ["TestDownload"]),
        .executable(
            name: "ListModels",
            targets: ["ListModels"]),
        .executable(
            name: "DeleteModels",
            targets: ["DeleteModels"]),
        .executable(
            name: "DeleteModel",
            targets: ["DeleteModel"]),
        .executable(
            name: "ValidateModels",
            targets: ["ValidateModels"]),
        .executable(
            name: "TestTranscription",
            targets: ["TestTranscription"]),
        .executable(
            name: "TestLiveTranscription",
            targets: ["TestLiveTranscription"]),
        .executable(
            name: "TestSentenceSplitter",
            targets: ["TestSentenceSplitter"]),
        .executable(
            name: "TestLLMClient",
            targets: ["TestLLMClient"]),
        .executable(
            name: "TestMediaRemote",
            targets: ["TestMediaRemote"]),
        .executable(
            name: "TestAudioActivity",
            targets: ["TestAudioActivity"]),
        .executable(
            name: "RecordScreen",
            targets: ["RecordScreen"]),
        .executable(
            name: "TranscribeVideo",
            targets: ["TranscribeVideo"]),
        .executable(
            name: "TestProcessTap",
            targets: ["TestProcessTap"]),
        .executable(
            name: "TestFileTranscribe",
            targets: ["TestFileTranscribe"]),
        .executable(
            name: "TestEngineGate",
            targets: ["TestEngineGate"]),
        .executable(
            name: "TestStreamingDictation",
            targets: ["TestStreamingDictation"]),
        .executable(
            name: "TestTTSBench",
            targets: ["TestTTSBench"]),
        .executable(
            name: "TestNeuTTS",
            targets: ["TestNeuTTS"]),
        .library(
            name: "SharedModels",
            targets: ["SharedModels"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "1.8.0"),
        .package(url: "https://github.com/argmaxinc/WhisperKit", from: "0.13.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.7.9"),
        // Git submodule. Build its framework once with ThirdParty/neutts/runtime/scripts/build_apple.sh (build.sh does it).
        .package(name: "NeuTTS", path: "ThirdParty/neutts/runtime")
    ],
    targets: [
        .target(
            name: "ObjCExceptionCatcher",
            path: "ObjCSupport"),
        .target(
            name: "SharedModels",
            dependencies: ["WhisperKit", "FluidAudio", "ObjCExceptionCatcher",
                           .product(name: "NeuTTS", package: "NeuTTS")],
            path: "SharedSources"),
        .executableTarget(
            name: "Murmur",
            dependencies: ["KeyboardShortcuts", "WhisperKit", "SharedModels", "FluidAudio"],
            path: "Sources",
            exclude: ["Assets.xcassets", "AppIcon.icns"],
            linkerSettings: [
                // Embed Info.plist into the bare `swift run` binary. Without it,
                // TCC has no usage descriptions to show, so the system-audio
                // permission prompt never appears and process taps record silence.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Info.plist"
                ])
            ]),
        .executableTarget(
            name: "TestDownload",
            dependencies: ["WhisperKit", "SharedModels"],
            path: "tests/test-download"),
        .executableTarget(
            name: "ListModels",
            dependencies: ["WhisperKit", "SharedModels"],
            path: "tools/list-models"),
        .executableTarget(
            name: "DeleteModels",
            dependencies: ["SharedModels"],
            path: "tools/delete-models"),
        .executableTarget(
            name: "DeleteModel",
            dependencies: ["SharedModels"],
            path: "tools/delete-model"),
        .executableTarget(
            name: "ValidateModels",
            dependencies: ["WhisperKit", "SharedModels"],
            path: "tools/validate-models"),
        .executableTarget(
            name: "TestTranscription",
            dependencies: ["WhisperKit", "SharedModels"],
            path: "tests/test-transcription"),
        .executableTarget(
            name: "TestLiveTranscription",
            dependencies: ["WhisperKit", "SharedModels"],
            path: "tests/test-live-transcription"),
        .executableTarget(
            name: "TestSentenceSplitter",
            dependencies: ["SharedModels"],
            path: "tests/test-sentence-splitter"),
        .executableTarget(
            name: "TestLLMClient",
            dependencies: ["SharedModels"],
            path: "tests/test-llm-client"),
        .executableTarget(
            name: "TestMediaRemote",
            dependencies: [],
            path: "tests/test-media-remote"),
        .executableTarget(
            name: "TestAudioActivity",
            dependencies: [],
            path: "tests/test-audio-activity"),
        .executableTarget(
            name: "RecordScreen",
            dependencies: [],
            path: "tools/record-screen"),
        .executableTarget(
            name: "TranscribeVideo",
            dependencies: [],
            path: "tools/transcribe-video"),
        .executableTarget(
            name: "TestProcessTap",
            dependencies: [],
            path: "tests/test-process-tap"),
        .executableTarget(
            name: "TestFileTranscribe",
            dependencies: ["SharedModels"],
            path: "tests/test-file-transcribe"),
        .executableTarget(
            name: "TestEngineGate",
            dependencies: ["SharedModels"],
            path: "tests/test-engine-gate"),
        .executableTarget(
            name: "TestStreamingDictation",
            dependencies: ["SharedModels", "FluidAudio"],
            path: "tests/test-streaming-dictation"),
        .executableTarget(
            name: "TestTTSBench",
            dependencies: ["FluidAudio"],
            path: "tests/test-tts-bench"),
        .executableTarget(
            name: "TestNeuTTS",
            dependencies: ["SharedModels"],
            path: "tests/test-neutts"),
        .executableTarget(name: "TestMicBleed", dependencies: ["SharedModels"], path: "tests/test-mic-bleed"),
        .testTarget(
            name: "SharedModelsTests",
            dependencies: ["SharedModels"],
            path: "tests/SharedModelsTests")
    ]
)

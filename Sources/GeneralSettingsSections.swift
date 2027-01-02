import SwiftUI
import ServiceManagement
import KeyboardShortcuts
import SharedModels

struct StartupSection: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Section("Startup") {
            Toggle("Launch Murmur at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { setLaunchAtLogin($0) }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            print("Failed to \(enabled ? "enable" : "disable") launch at login: \(error)")
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct ShortcutKeysSection: View {
    private static let rows: [(String, KeyboardShortcuts.Name, KeyboardShortcuts.Shortcut?)] = [
        ("Dictation", .startRecording, .init(.c, modifiers: [.command, .option])),
        ("Command mode (edit selected text by voice)", .commandMode, .init(.e, modifiers: [.command, .option])),
        ("Read selected text aloud", .readSelectedText, .init(.s, modifiers: [.command, .option])),
        ("Paste last transcription", .pasteLastTranscription, .init(.v, modifiers: [.command, .option])),
        ("Show history", .showHistory, .init(.a, modifiers: [.command, .option])),
        ("Draft editing", .draftEditing, .init(.d, modifiers: [.command, .option])),
        ("Capture call", .captureCall, .init(.h, modifiers: [.command, .option])),
        ("OpenClaw", .openclawRecording, .init(.o, modifiers: [.command, .option])),
        ("Podcast", .podcastToggle, .init(.p, modifiers: [.command, .option])),
    ]

    var body: some View {
        Section {
            ForEach(Self.rows, id: \.1.rawValue) { label, name, _ in
                HStack {
                    Text(label)
                    Spacer()
                    KeyboardShortcuts.Recorder(for: name)
                }
            }
            HStack {
                Spacer()
                Button("Reset Shortcuts to Defaults") {
                    for (_, name, shortcut) in Self.rows { KeyboardShortcuts.setShortcut(shortcut, for: name) }
                }
            }
        } header: {
            Text("Keyboard shortcuts")
        } footer: {
            SettingsFooter {
                Text("Escape cancels a recording without pasting, and stops reading aloud.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct OptionKeySection: View {
    @AppStorage("ptt.stt.enabled") private var rightOption = true
    @AppStorage("ptt.openClaw.enabled") private var leftOption = true
    @AppStorage("ptt.spaceToHandsFree") private var spaceToHandsFree = true

    var body: some View {
        Section {
            Toggle("Right Option: dictation", isOn: $rightOption)
            Toggle("Press Space while holding Right Option to go hands-free", isOn: $spaceToHandsFree)
                .disabled(!rightOption)
            Toggle("Left Option: OpenClaw", isOn: $leftOption)
        } header: {
            Text("Option-key double-tap")
        } footer: {
            SettingsFooter {
                Text("Double-tap and hold an Option key to talk, and let go to stop. While holding Right Option, Return flips whether Return is pressed after pasting, for this dictation only. Left Option also interrupts Read Aloud, the podcast and draft editing while they run, even when OpenClaw is off.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct AudioWhileRecordingSection: View {
    @AppStorage(AudioDuckMode.userDefaultsKey) private var duckModeRaw = AudioDuckMode.current.rawValue
    @AppStorage("stt.preventSleep") private var preventSleep = true

    var body: some View {
        Section {
            Picker("Other audio", selection: $duckModeRaw) {
                Text("Leave it alone").tag(AudioDuckMode.off.rawValue)
                Text("Mute the speakers while recording").tag(AudioDuckMode.recording.rawValue)
                Text("Pause media while recording and reading aloud").tag(AudioDuckMode.recordingAndPlayback.rawValue)
            }
            .pickerStyle(.radioGroup)
            Toggle("Keep the Mac awake while recording", isOn: $preventSleep)
        } header: {
            Text("While recording")
        } footer: {
            SettingsFooter {
                Text("Muting keeps a movie or call playing on this Mac out of your dictation; turning the volume down isn't enough, since speech recognition still picks up quiet playback word for word. Headphones are left alone. Pausing stops Music, Spotify or whatever owns Now Playing, and resumes it afterwards.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct AudioDevicesSection: View {
    @ObservedObject private var devices = AudioDeviceManager.shared
    @AppStorage(AudioDeviceManager.builtInMicWithBluetoothKey) private var builtInMicWithBluetooth = true

    var body: some View {
        Section {
            devicePicker("Microphone", list: devices.availableInputDevices,
                         useDefault: $devices.useSystemDefaultInput, selected: $devices.selectedInputDeviceUID)
            Toggle("Use the Mac\u{2019}s microphone while Bluetooth headphones are connected", isOn: $builtInMicWithBluetooth)
                .disabled(!devices.useSystemDefaultInput)
            devicePicker("Speaker", list: devices.availableOutputDevices,
                         useDefault: $devices.useSystemDefaultOutput, selected: $devices.selectedOutputDeviceUID)
        } header: {
            Text("Devices")
        } footer: {
            SettingsFooter {
                Text("Recording through AirPods or other Bluetooth headphones switches them to a mono headset mode: playback sounds muffled while you speak, and each recording starts 1\u{2013}2 seconds late. With this on, Murmur records from the Mac\u{2019}s own microphone instead and the headphones keep playing normally. Applies when the microphone is set to System default.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .onAppear { devices.refreshDeviceList() }
    }

    private static let systemDefault = "system_default"

    private func devicePicker(_ title: String, list: [AudioDevice], useDefault: Binding<Bool>, selected: Binding<String?>) -> some View {
        let choice = Binding<String>(
            get: { useDefault.wrappedValue ? Self.systemDefault : (selected.wrappedValue ?? Self.systemDefault) },
            set: { uid in
                useDefault.wrappedValue = uid == Self.systemDefault
                if uid != Self.systemDefault { selected.wrappedValue = uid }
                devices.savePreferences()
            }
        )
        return Picker(title, selection: choice) {
            Text("System default").tag(Self.systemDefault)
            Divider()
            ForEach(list.filter { $0.uid != Self.systemDefault }, id: \.uid) { Text($0.name).tag($0.uid) }
            if !useDefault.wrappedValue, let uid = selected.wrappedValue, !list.contains(where: { $0.uid == uid }) {
                Text("Not connected").tag(uid)
            }
        }
    }
}

struct CallCaptureSection: View {
    @AppStorage("callCapture.autoTranscribe") private var autoTranscribe = true

    var body: some View {
        Section {
            Toggle("Transcribe when capture stops", isOn: $autoTranscribe)
        } header: {
            Text("After a call")
        } footer: {
            SettingsFooter {
                Text("Start and stop capturing with the Capture Call shortcut (General) or from the menu bar. Transcripts appear in History.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

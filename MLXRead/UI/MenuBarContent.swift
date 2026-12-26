import SwiftUI

struct MenuBarContent: View {
    @Environment(SpeechCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings
    @Environment(ModelStore.self) private var modelStore
    @Environment(SelectionAccessService.self) private var permissions
    @Environment(UpdateService.self) private var updates
    @Environment(AppState.self) private var appState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            Text(statusLine)
            Text("Shortcut: \(permissions.shortcutStatus.text)")

            recoveryContent

            if coordinator.lastReadWasTruncated {
                Text("Selection shortened to limit")
            }

            Divider()

            Button("Read Selection") {
                coordinator.beginReadingSelection()
            }
            .keyboardShortcut("r")
            .disabled(coordinator.state.isBusy || !permissions.isTrusted ||
                      modelStore.availability(for: settings.selectedModel, voice: settings.speechConfiguration.voice,
                                              language: settings.speechConfiguration.language) != nil)

            Button("Stop") {
                coordinator.stop()
            }
            .keyboardShortcut(".")
            .disabled(!coordinator.state.isBusy)

            if permissions.shortcutNeedsRetry {
                Button("Retry Shortcut") { permissions.retryShortcut() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }

            Divider()

            Picker("Model", selection: modelBinding) {
                ForEach(ModelManifest.all) { model in
                    Text(model.displayName).tag(model.id)
                }
            }
            .disabled(coordinator.state.isBusy)

            if settings.selectedModel.supportsVoices,
               modelStore.state(for: settings.selectedModel) == .downloaded {
                let voices = modelStore.availableVoices(for: settings.selectedModel)
                if !voices.isEmpty {
                    Picker("Voice", selection: voiceBinding) {
                        if let selectedVoice = settings.speechConfiguration.voice, !voices.contains(selectedVoice) {
                            Text("\(settings.selectedModel.voiceOption(selectedVoice).name) (unavailable)")
                                .tag(selectedVoice).disabled(true)
                        }
                        ForEach(voices, id: \.self) { voice in
                            let model = settings.selectedModel
                            Text(model.voiceOption(voice).menuLabel).tag(voice)
                                .disabled(!model.canRead(voice: voice, language: model.readingLanguage(
                                    voice: voice, requested: settings.selectedLanguage)))
                        }
                    }
                    .disabled(coordinator.state.isBusy)
                }
            }

            Picker("Speed", selection: speedBinding) {
                ForEach(Array(Set([0.5, 0.8, 1.0, 1.25, 1.5, 2.0, settings.speechSpeed])).sorted(), id: \.self) { speed in
                    Text(String(format: "%g×", speed)).tag(speed)
                }
            }
            if coordinator.state.isBusy {
                Text("Speed applies to next reading")
            }

            Divider()

            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",")

            if updates.isConfigured {
                Button("Check for Updates…") {
                    updates.checkForUpdates()
                }
                .disabled(!updates.canCheckForUpdates)
            }

            Toggle("Launch at Login", isOn: launchAtLoginBinding)

            Divider()

            Button("Quit MLXRead") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private var statusLine: String {
        if case .failed = coordinator.state { return coordinator.state.displayName }
        if coordinator.state.isBusy { return coordinator.state.displayName }
        if case .downloading(let fraction) = modelStore.state(for: settings.selectedModel) {
            return "Downloading voice · \(Int(max(0, min(1, fraction)) * 100))%"
        }
        return coordinator.state.displayName
    }

    @ViewBuilder
    private var recoveryContent: some View {
        switch coordinator.state {
        case .permissionRequired, .failed(.accessibilityPermissionMissing):
            Text("Selection access is required.")
            Button("Open Permissions…") { showSettings(.permissions) }
        case .modelRequired, .failed(.modelFilesIncomplete), .failed(.modelLoadFailed):
            Text("Voice assets are unavailable.")
            Button("Open Models…") { showSettings(.models) }
        case .voiceRequired, .failed(.incompatibleVoice):
            Text("Choose a compatible voice.")
            Button("Open Voice Settings…") { showSettings(.voice) }
        case .failed(.noSelectionFound), .failed(.selectionNotExposed), .failed(.clipboardFallbackFailed):
            Text("No accessible text was found.")
            Text("Return to the source app.")
            Text("Select accessible text.")
            Text("Then choose Read Selection.")
        case .failed:
            Text("Reading failed. Try again.")
        default:
            if permissions.shortcutNeedsRetry {
                Text("Read Selection still works.")
            }
        }
    }

    private func showSettings(_ tab: SettingsTab) {
        appState.settingsTab = tab
        openSettings()
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { settings.selectedModelID },
            set: { newValue in
                if let model = ModelManifest.model(withID: newValue) {
                    settings.selectModel(model)
                }
                coordinator.refreshAvailability(clearFailure: true)
            }
        )
    }

    private var voiceBinding: Binding<String> {
        Binding(
            get: { settings.speechConfiguration.voice ?? "" },
            set: {
                settings.selectedVoice = $0
                coordinator.refreshAvailability(clearFailure: true)
            }
        )
    }

    private var speedBinding: Binding<Double> {
        Binding(
            get: { settings.speechSpeed },
            set: { settings.speechSpeed = $0 }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { appState.launchAtLoginEnabled },
            set: { appState.setLaunchAtLogin($0) }
        )
    }
}

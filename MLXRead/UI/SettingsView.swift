import SwiftUI

enum SettingsTab: Hashable { case voice, general, models, permissions, report }

struct SettingsView: View {
    var showSetup: () -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        TabView(selection: $appState.settingsTab) {
            VoiceSettingsView()
                .tabItem { Label("Voice", systemImage: "person.wave.2") }
                .tag(SettingsTab.voice)
            GeneralSettingsView(showSetup: showSetup)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ModelSettingsView()
                .tabItem { Label("Models", systemImage: "internaldrive") }
                .tag(SettingsTab.models)
            PermissionView()
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
                .tag(SettingsTab.permissions)
            ReportProblemView()
                .tabItem { Label("Report", systemImage: "exclamationmark.bubble") }
                .tag(SettingsTab.report)
        }
        .font(.body)
        .frame(width: 600, height: 680)
    }
}

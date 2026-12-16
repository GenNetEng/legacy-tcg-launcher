import AppKit
import LauncherCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: LauncherModel
    @State private var revealed: Set<ProfileField> = []
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Sidebar(model: model, confirmDelete: $confirmDelete)
                    .frame(width: 190)
                Divider()
                Editor(model: model, revealed: $revealed)
            }
            Divider()
            StatusBar(model: model)
        }
        .task {
            model.load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                model.refreshRunning()
            }
        }
        .onChange(of: model.selectedID) { old, _ in
            // Reset on user switch only; a draft's id remap after first save keeps the reveal state.
            if let old, model.profiles.contains(where: { $0.id == old }) { revealed = [] }
        }
        .confirmationDialog(
            "Delete “\(model.selectedProfile?.name ?? "")”?",
            isPresented: $confirmDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.deleteSelected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the profile and its secrets from the launcher. The game is not changed.")
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: LauncherModel
    @Binding var confirmDelete: Bool

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
                ForEach(model.profiles) { p in
                    HStack {
                        Text(p.name).lineLimit(1)
                        Spacer()
                        if p.id == model.lastAppliedID {
                            Text(model.gameRunning ? "● running" : "●")
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel(model.gameRunning ? "Running" : "Last applied")
                        }
                    }
                    .tag(p.id)
                }
            }
            Divider()
            HStack(spacing: 4) {
                Button { model.addProfile() } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add profile")
                Button { model.duplicateSelected() } label: { Image(systemName: "plus.square.on.square") }
                    .disabled(model.selectedProfile == nil || !model.issues.isEmpty)
                    .accessibilityLabel("Duplicate profile")
                Button { confirmDelete = true } label: { Image(systemName: "minus") }
                    .disabled(model.selectedProfile == nil)
                    .accessibilityLabel("Delete profile")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(6)
        }
    }
}

private struct Editor: View {
    @Bindable var model: LauncherModel
    @Binding var revealed: Set<ProfileField>

    private let secrets: Set<ProfileField> = [.iosAppSecret, .androidAppSecret, .windowsAppSecret, .macAppSecret]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let banner = model.banner {
                Text(banner)
                    .font(.callout).foregroundStyle(.red)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
            if let p = model.selectedProfile {
                Text(p.name).font(.title2.bold())
                ForEach(ProfileField.allCases, id: \.self) { field in
                    FieldRow(model: model, profile: p, field: field,
                             isSecret: secrets.contains(field), revealed: $revealed)
                }
            } else {
                Spacer()
                Text("No profiles. Click + to add one.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
            Divider()
            BundleRow(model: model)
            HStack {
                Spacer()
                Button {
                    Task { await model.play() }
                } label: {
                    Label("Play", systemImage: "play.fill").padding(.horizontal, 12)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.playBlocker != nil || model.isLaunching)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private func keyPath(_ f: ProfileField) -> WritableKeyPath<Profile, String> {
    switch f {
    case .name: \.name
    case .hostname: \.config.hostname
    case .versionURL: \.config.versionURL
    case .assetURL: \.config.assetURL
    case .iosAppSecret: \.config.iosAppSecret
    case .androidAppSecret: \.config.androidAppSecret
    case .windowsAppSecret: \.config.windowsAppSecret
    case .macAppSecret: \.config.macAppSecret
    }
}

private struct FieldRow: View {
    @Bindable var model: LauncherModel
    let profile: Profile
    let field: ProfileField
    let isSecret: Bool
    @Binding var revealed: Set<ProfileField>

    private var text: Binding<String> {
        let id = profile.id, kp = keyPath(field)
        return Binding(get: { model.profiles.first { $0.id == id }?[keyPath: kp] ?? "" },
                       set: { v in model.edit(id) { $0[keyPath: kp] = v } })
    }
    private var label: String { field.displayName }

    var body: some View {
        let issue = model.issues[field]
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .trailing)
                Group {
                    if isSecret && !revealed.contains(field) {
                        SecureField(label, text: text)
                    } else {
                        TextField(label, text: text).font(.system(.body, design: .monospaced))
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(issue == nil ? .clear : .red, lineWidth: 1.5))
                .accessibilityLabel(label)
                if isSecret {
                    Button {
                        if revealed.contains(field) { revealed.remove(field) } else { revealed.insert(field) }
                    } label: { Image(systemName: revealed.contains(field) ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(revealed.contains(field) ? "Hide \(label)" : "Reveal \(label)")
                }
            }
            if let issue {
                Text(issue.message).font(.caption).foregroundStyle(.red).padding(.leading, 138)
            }
        }
    }
}

private struct BundleRow: View {
    @Bindable var model: LauncherModel

    var body: some View {
        HStack {
            Text("Bundle").foregroundStyle(.secondary).frame(width: 130, alignment: .trailing)
            Text(model.bundleURL.path)
                .font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(model.bundle == nil ? .red : .secondary.opacity(0.4)))
            Button("Choose…") { choose() }
            if model.bundle != nil {
                Label("valid", systemImage: "checkmark").foregroundStyle(.green).font(.callout)
            } else {
                Label("invalid", systemImage: "xmark").foregroundStyle(.red).font(.callout)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = model.bundleURL.deletingLastPathComponent()
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.setBundleURL(url) }
    }
}

private struct StatusBar: View {
    @Bindable var model: LauncherModel

    var body: some View {
        HStack {
            Text(model.status.text)
                .foregroundStyle(model.status.kind == .error ? .red : .primary)
                .lineLimit(2)
            if model.status.offersAppManagementSettings {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(.bar)
    }
}

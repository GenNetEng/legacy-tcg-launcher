import AppKit
import LauncherCore
import SwiftUI

struct ImportSheet: View {
    @Bindable var model: LauncherModel
    let onImported: () -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Mode { case paste, file, url }
    @State private var mode: Mode
    @State private var text = ""
    @State private var fileName: String?
    @State private var fileError: String?
    @State private var nameOverride: String?
    @State private var reveal = false
    @State private var saveError: String?
    @State private var session: ProfileURLImport
    @State private var fetchTask: Task<Void, Never>?

    /// `session` and `startInURLMode` exist so offscreen renders can drive the URL states with a real fetcher.
    init(model: LauncherModel, session: ProfileURLImport? = nil, startInURLMode: Bool = false, onImported: @escaping () -> Void) {
        self.model = model
        self.onImported = onImported
        _mode = State(initialValue: startInURLMode ? .url : .paste)
        _session = State(initialValue: session ?? ProfileURLImport(fetcher: ProfileFetcher(transport: NetworkProbeTransport())))
    }

    private var pastedParse: Result<ImportDraft, CakeConfigError>? {
        guard !text.isEmpty else { return nil }
        do { return .success(try ProfileImport.draft(from: text, existingNames: model.profiles.map(\.name))) }
        catch let e as CakeConfigError { return .failure(e) }
        catch { return nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Import cake.cfg").font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong)
            Picker("Source", selection: $mode) {
                Text("Paste").tag(Mode.paste)
                Text("Choose file…").tag(Mode.file)
                Text("URL").tag(Mode.url)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 300)
            .onChange(of: mode) { _, m in
                fetchTask?.cancel(); session.cancel(); session.urlText = ""
                text = ""; fileName = nil; fileError = nil; nameOverride = nil; saveError = nil; reveal = false
                if m == .file { chooseFile() }
            }
            if mode == .paste {
                TextEditor(text: $text).font(.system(size: 11, design: .monospaced)).scrollContentBackground(.hidden)
                    .padding(6).frame(height: 70)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.bg))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(failure != nil ? Color.offlineRed : .hairlineStrong))
                    .accessibilityLabel("Paste cake.cfg text")
            } else if mode == .url {
                urlRow
            } else {
                HStack {
                    Text(fileName ?? "No file chosen").foregroundStyle(Color.textMuted)
                    Spacer()
                    Button("Choose file…") { chooseFile() }.buttonStyle(AppButtonStyle(kind: .secondary))
                }
            }
            if let failure { Label(failure, systemImage: "xmark").foregroundStyle(Color.offlineRed) }
            if let fileError { Label(fileError, systemImage: "xmark").foregroundStyle(Color.offlineRed) }
            warning
                .foregroundStyle(Color(hex: 0xE8D88A)).padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.warnYellow.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.warnYellow.opacity(0.35)))
            if let d = sourceDraft { preview(d) }
            if let saveError { Text(saveError).foregroundStyle(Color.offlineRed) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(AppButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Import as new profile") { save() }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || (draft?.name.trimmingCharacters(in: .whitespaces).isEmpty ?? true))
            }
        }
        .onChange(of: text) { _, _ in reveal = false }
        .onChange(of: session.phase) { _, phase in
            nameOverride = nil; reveal = false; saveError = nil
            switch phase {
            case .loaded: AccessibilityNotification.Announcement("Fetched. Review the profile below.").post()
            case .failed(let e): AccessibilityNotification.Announcement(e.message).post()
            default: break
            }
        }
        .onDisappear { fetchTask?.cancel(); session.cancel() }
        .font(.system(size: 13))
        .padding(18).frame(width: 520).background(Color.surface)
        .preferredColorScheme(.dark)
    }

    private var draft: ImportDraft? {
        guard var d = sourceDraft else { return nil }
        if let nameOverride { d.name = nameOverride }
        return d
    }

    private var sourceDraft: ImportDraft? {
        if mode == .url {
            if case .loaded(let d) = session.phase { return d }
            return nil
        }
        if case .success(let d) = pastedParse { return d }
        return nil
    }

    /// The host is attacker-influenced text: appended verbatim so markdown characters in it cannot restyle the warning.
    private var warning: Text {
        let base = Text("⚠ A cake.cfg replaces the server **and its app secrets**. Only import files from someone you trust.")
        guard mode == .url else { return base + Text(" Nothing is sent anywhere.") }
        guard case .success(let u) = ProfileFetcher.validateURL(session.urlText), let host = u.host else {
            return base + Text(" Nothing from your profiles is sent.")
        }
        let name = Text(verbatim: host).bold()
        if case .loaded = session.phase { return base + Text(" Fetched from ") + name + Text(".") }
        return base + Text(" This will contact ") + name + Text("; nothing from your profiles is sent.")
    }

    private var urlRow: some View {
        HStack(spacing: 8) {
            TextField("https://example.com/cake.cfg", text: $session.urlText)
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).fieldChrome(invalid: failure != nil)
                .disabled(session.phase == .fetching)
                .onSubmit { startFetch() }
                .accessibilityLabel("cake.cfg URL")
            Button(session.phase == .fetching ? "Fetching…" : "Fetch") { startFetch() }
                .buttonStyle(AppButtonStyle(kind: .secondary)).disabled(!session.canFetch)
        }
    }

    private func startFetch() {
        guard session.canFetch else { return }
        let names = model.profiles.map(\.name)
        fetchTask = Task { await session.fetch(existingNames: names) }
    }

    private var failure: String? {
        if mode == .url {
            if case .failed(let e) = session.phase { return e.message }
            return nil
        }
        guard case .failure(let e) = pastedParse else { return nil }
        // Never echo values: they may be secrets.
        switch e {
        case .malformedLine(let n, _): return "Line \(n): expected “key = value”."
        case .missingKey(let k): return "Missing key: \(k)."
        case .duplicateKey(let k): return "Duplicate key: \(k)."
        case .unknownKey(let k): return "Unknown key: \(k)."
        case .emptyValue(let k), .invalidValue(let k): return "Invalid value for \(k)."
        }
    }

    private func preview(_ d: ImportDraft) -> some View {
        let name = Binding(get: { nameOverride ?? d.name }, set: { nameOverride = $0 })
        let secrets = [d.config.iosAppSecret, d.config.androidAppSecret, d.config.windowsAppSecret, d.config.macAppSecret]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("Name").foregroundStyle(Color.textMuted).frame(width: 90, alignment: .trailing)
                TextField("Name", text: name).font(.system(size: 12, design: .monospaced)).fieldChrome().accessibilityLabel("Name")
            }
            if nameOverride == nil && d.wasRenamed {
                Text("Name taken, suggested. Edit if you like.").font(.caption).foregroundStyle(Color.textMuted).padding(.leading, 102)
            }
            value("Hostname", d.config.hostname)
            value("Version URL", d.config.versionURL)
            value("Asset URL", d.config.assetURL)
            HStack(alignment: .top, spacing: 12) {
                Text("Secrets").foregroundStyle(Color.textMuted).frame(width: 90, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(reveal ? "4 found" : "4 found, masked").foregroundStyle(Color.textStrong)
                        Button(reveal ? "Hide" : "Reveal") { reveal.toggle() }.buttonStyle(.plain).foregroundStyle(Color.primaryHi)
                    }
                    if reveal { ForEach(secrets.indices, id: \.self) { Text(secrets[$0]).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.textStrong) } }
                }
            }
        }
    }

    private func value(_ label: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).foregroundStyle(Color.textMuted).frame(width: 90, alignment: .trailing)
            Text(v).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.textStrong).lineLimit(1).truncationMode(.middle)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileError = nil
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
        guard size <= 64 * 1024, let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) else {
            fileError = "Couldn't read that file as text (max 64 KB)."
            return
        }
        text = s; fileName = url.lastPathComponent; nameOverride = nil
    }

    private func save() {
        guard let d = draft else { return }
        switch model.saveImport(d) {
        case .saved: onImported(); dismiss()
        case .invalid(let issues): saveError = issues[.name]?.message ?? "Profile has invalid values."
        case .failed: saveError = "Couldn't save the profile."
        }
    }
}

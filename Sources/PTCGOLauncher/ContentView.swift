import AppKit
import LauncherCore
import SwiftUI

private enum Tab { case play, edit }

struct ContentView: View {
    @Bindable var model: LauncherModel
    @Binding var showHowItWorks: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: Tab = .play
    @State private var confirmDelete = false
    @State private var showImport = false
    @State private var mode: AppMode = .servers
    @State private var askLeave = false
    @State private var pendingLeave: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            if let update = model.bannerUpdate { UpdateBanner(update: update, later: { model.dismissUpdate() }) }
            if mode == .directory {
                DirectoryView(model: model, mode: mode, switchMode: switchMode, onAdded: { mode = .servers; model.listings.select(nil); tab = .play })
            } else {
            HStack(spacing: 0) {
                Sidebar(model: model, confirmDelete: $confirmDelete, showImport: $showImport, mode: mode, switchMode: switchMode,
                        select: { id in leaveEdit { model.select(id) } },
                        add: { leaveEdit { model.addProfile(); tab = .edit } })
                    .frame(width: 200)
                Rectangle().fill(Color.hairline).frame(width: 1)
                VStack(spacing: 0) {
                    TabBar(model: model, tab: $tab, leaveEdit: leaveEdit)
                    if model.selectedProfile == nil {
                        EmptyState(add: { leaveEdit { model.addProfile(); tab = .edit } })
                    } else if tab == .edit && model.isEditing {
                        EditForm(model: model)
                    } else {
                        PlayHero(model: model)
                    }
                    BottomBar(model: model)
                }
            }
            }
            StatusBar(model: model)
        }
        .background(Color.bg)
        .foregroundStyle(Color.textBody)
        .task {
            model.load()
            model.setActive(scenePhase == .active)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                model.refreshRunning()
            }
        }
        .onChange(of: scenePhase) { _, phase in model.setActive(phase == .active) }
        .onChange(of: model.isEditing) { _, editing in if !editing { tab = .play } }
        .sheet(isPresented: $showImport) { ImportSheet(model: model, onImported: { tab = .play }) }
        .sheet(isPresented: $showHowItWorks) { HowItWorksSheet() }
        .onChange(of: showHowItWorks) { _, show in if show && showImport { showHowItWorks = false } } // cannot stack on the import sheet
        .alert(model.manualUpdateResult?.alertText.title ?? "", isPresented: Binding(
            get: { model.manualUpdateResult != nil }, set: { if !$0 { model.clearManualUpdateResult() } })) {
            Button("OK") { model.clearManualUpdateResult() }
        } message: {
            Text(model.manualUpdateResult?.alertText.message ?? "")
        }
        .confirmationDialog("Delete “\(model.selectedProfile?.name ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteSelected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the profile from the launcher. The game is not changed.")
        }
        .confirmationDialog("Save changes to “\(model.draft?.name ?? "")”?", isPresented: $askLeave, titleVisibility: .visible) {
            Button("Save") { if model.commitEdit() { runPending() } else { pendingLeave = nil } }
            Button("Discard", role: .destructive) { model.cancelEdit(); runPending() }
            Button("Cancel", role: .cancel) { pendingLeave = nil }
        } message: {
            Text("You have unsaved changes.")
        }
    }

    /// Servers <-> Directory. Leaving Directory cancels its fetch and probes; entering it leaves any open edit first.
    private func switchMode(_ new: AppMode) {
        guard new != mode else { return }
        if new == .directory {
            leaveEdit { mode = .directory }
        } else {
            model.listings.select(nil)
            mode = .servers
        }
    }

    private func runPending() { let f = pendingLeave; pendingLeave = nil; f?() }

    /// Runs `then` once the edit session is closed: silently if nothing changed, else after Save/Discard.
    private func leaveEdit(_ then: @escaping () -> Void) {
        guard model.isEditing else { then(); return }
        if model.draft == model.profiles.first(where: { $0.id == model.draft?.id }) {
            model.cancelEdit(); then()
        } else {
            pendingLeave = then; askLeave = true
        }
    }
}

// MARK: sidebar

private struct Sidebar: View {
    @Bindable var model: LauncherModel
    @Binding var confirmDelete: Bool
    @Binding var showImport: Bool
    let mode: AppMode
    let switchMode: (AppMode) -> Void
    let select: (UUID?) -> Void
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SidebarBrand()
            ModeSwitch(mode: mode, select: switchMode)
            Text("SERVERS").font(.system(size: 11)).tracking(0.9).foregroundStyle(Color.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.profiles) { p in
                        let selected = p.id == model.selectedID
                        Button { select(p.id) } label: {
                            HStack(spacing: 9) {
                                StatusDot(presentation: presentation(p)).help(presentation(p).label)
                                Text(p.name).lineLimit(1).foregroundStyle(selected ? Color.textStrong : .textBody)
                                Spacer(minLength: 4)
                                if p.id == model.lastAppliedID {
                                    Text(model.gameRunning ? "● running" : "●").font(.caption).foregroundStyle(Color.textMuted)
                                        .accessibilityLabel(model.gameRunning ? "Running" : "Last applied")
                                }
                            }
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color.raised : .clear)
                            .overlay(alignment: .leading) { Rectangle().fill(selected ? Color.primaryTeal : .clear).frame(width: 3) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            Rectangle().fill(Color.hairline).frame(height: 1)
            HStack(spacing: 2) {
                iconButton("plus", "Add profile", action: add)
                iconButton("plus.square.on.square", "Duplicate profile", action: { model.duplicateSelected() })
                    .disabled(model.selectedProfile == nil || model.isEditing)
                iconButton("minus", "Delete profile", action: { confirmDelete = true })
                    .disabled(model.selectedProfile == nil || model.isEditing)
                Spacer()
                Button { showImport = true } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .buttonStyle(AppButtonStyle(kind: .ghost))
                    .disabled(model.isEditing)
                    .accessibilityLabel("Import cake.cfg")
            }
            .padding(6)
            Text(AppVersion.label(info: Bundle.main.infoDictionary))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 8)
                .accessibilityLabel("Version \(AppVersion.label(info: Bundle.main.infoDictionary))")
        }
        .background(Color.surface)
    }

    private func presentation(_ p: Profile) -> ServerStatusPresentation {
        ServerStatusPresentation(status: model.statuses[p.id], hostname: p.config.hostname, checkedAt: model.checkedAt[p.id], now: Date())
    }

    private func iconButton(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).frame(width: 28, height: 28) }
            .buttonStyle(.plain).foregroundStyle(Color.textMuted).accessibilityLabel(label)
    }
}

// MARK: tabs

private struct TabBar: View {
    @Bindable var model: LauncherModel
    @Binding var tab: Tab
    let leaveEdit: (@escaping () -> Void) -> Void

    var body: some View {
        HStack(spacing: 26) {
            tabButton("Play", .play) { leaveEdit { tab = .play } }
            tabButton("Edit", .edit) { if !model.isEditing { model.beginEditing() }; tab = .edit }
                .disabled(model.selectedProfile == nil)
            Spacer()
            if model.isEditing {
                Button("Cancel") { model.cancelEdit(); tab = .play }.buttonStyle(AppButtonStyle(kind: .secondary))
                Button("Save") { if model.commitEdit() { tab = .play } }
                    .buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(!model.issues.isEmpty)
            } else {
                Button { Task { await model.manualRefresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(AppButtonStyle(kind: .secondary)).disabled(model.selectedProfile == nil || model.isRefreshing)
            }
        }
        .padding(.horizontal, 24).frame(height: 48).background(Color.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }

    private func tabButton(_ title: String, _ t: Tab, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14)).foregroundStyle(tab == t ? Color.textStrong : .textMuted)
                .frame(height: 48)
                .overlay(alignment: .bottom) { Rectangle().fill(tab == t ? Color.primaryTeal : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == t ? .isSelected : [])
    }
}

private struct EmptyState: View {
    let add: () -> Void
    var body: some View {
        ZStack {
            GridPaper()
            VStack(spacing: 6) {
                SparkAppIcon(size: 84).padding(.bottom, 8)
                Text("No profiles yet").font(.system(size: 15)).foregroundStyle(Color.textStrong)
                Text("Add a server, or browse the Directory.").foregroundStyle(Color.textMuted)
                Button("Add server", action: add).buttonStyle(AppButtonStyle(kind: .primary)).padding(.top, 10)
            }
        }
    }
}

// MARK: play tab

private struct OfferItem: Identifiable {
    let offer: PatchOffer
    var id: String { offer.patch.zipSHA256 + String(offer.build) }
}

private struct PlayHero: View {
    @Bindable var model: LauncherModel
    @State private var showRestore = false

    var body: some View {
        if let p = model.selectedProfile {
            TimelineView(.periodic(from: .now, by: 5)) { timeline in
                let pres = ServerStatusPresentation(status: model.statuses[p.id], hostname: p.config.hostname,
                                                    checkedAt: model.checkedAt[p.id], now: timeline.date,
                                                    installedBuild: model.installedBuild)
                VStack(alignment: .leading, spacing: 14) {
                    Text(p.name).font(.system(size: 32, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.textStrong).lineLimit(1)
                    HStack(spacing: 8) {
                        StatusDot(presentation: pres)
                        Text(pres.label).fontWeight(.semibold)
                        if pres.latencyText != "—" { Text("· \(pres.latencyText)") }
                    }
                    .foregroundStyle(Color.textStrong).padding(.horizontal, 12).frame(height: 26)
                    .background(Capsule().fill(Color.bg.opacity(0.7)))
                    .overlay(Capsule().strokeBorder(Color.hairlineStrong))
                    .accessibilityElement(children: .ignore).accessibilityLabel(pres.accessibilityLabel)
                    let patch = model.patchCard
                    if patch.state != .none {
                        ClientPatchCardView(card: patch) { id in
                            switch id {
                            case .apply, .review: Task { await model.requestPatchOffer() }
                            case .restore: showRestore = true
                            case .retry: Task { await model.retryPatch() }
                            case .dismiss: model.dismissPatchError()
                            }
                        }
                    } else if let warning = pres.versionWarning {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warnYellow).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(warning.title).fontWeight(.semibold).foregroundStyle(Color.textStrong)
                                Text(warning.summary).foregroundStyle(Color.textStrong)
                                Text(warning.note).foregroundStyle(Color.textMuted)
                            }
                        }
                        .padding(12).frame(maxWidth: 520, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.warnYellow.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.warnYellow.opacity(0.5)))
                        .accessibilityElement(children: .ignore).accessibilityLabel(warning.accessibilityLabel)
                    }
                    if let reason = pres.reasonText {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reason).fontWeight(.semibold).foregroundStyle(Color.textStrong)
                            if let note = pres.reasonNote { Text(note).foregroundStyle(Color.textMuted) }
                        }
                        .padding(12).frame(maxWidth: 520, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(pres.reasonIsError ? Color.offlineRed.opacity(0.1) : Color.hairline.opacity(0.5)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(pres.reasonIsError ? Color.offlineRed.opacity(0.5) : Color.hairlineStrong))
                    }
                    if let banner = pres.bannerText { Text(banner).font(.system(size: 15)).frame(maxWidth: 520, alignment: .leading) }
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        InfoCard(title: "Server", value: pres.hostText, mono: true)
                        InfoCard(title: "Game port", value: pres.portText)
                        InfoCard(title: "Latency", value: pres.latencyText)
                        InfoCard(title: "Last checked", value: pres.lastCheckedText)
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(GridPaper().overlay { GeometryReader { geo in HeroWatermark(layout: WatermarkLayout(heroSize: geo.size)) } }.clipped())
            }
            .task(id: p.id) { await model.checkPatchStaleness() } // bound profiles only; capped, never blocks Play
            // Keyed on the offer, so a new offer always opens the dialog. Apply consumes the offer, which closes it.
            .sheet(item: Binding(get: { model.pendingOffer.map(OfferItem.init) }, set: { if $0 == nil { model.cancelPatch() } })) { item in
                ConsentSheetView(sheet: ConsentSheet(offer: item.offer), cancel: { model.cancelPatch() },
                                 apply: { Task { await model.confirmPatch() } })
            }
            .sheet(isPresented: $showRestore) {
                RestoreSheetView(sheet: RestoreSheet(fileCount: model.restoreFileCount), cancel: { showRestore = false },
                                 restore: { showRestore = false; Task { await model.restoreOriginalClient() } })
            }
        }
    }
}

/// The SparkLab mark, large, steel-only and faint, scaled to the hero and bleeding off its top-right corner, right and bottom edges (#91, mockup C).
/// Decorative: behind all content, no hit testing, hidden from VoiceOver.
private struct HeroWatermark: View {
    let layout: WatermarkLayout

    var body: some View {
        SparkAppIcon(size: layout.size)
            .grayscale(1)
            .opacity(0.07)
            .frame(width: layout.size, height: layout.size)
            .offset(x: layout.dx, y: layout.dy)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct InfoCard: View {
    let title: String
    let value: String
    var mono = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11)).foregroundStyle(Color.textMuted)
            Text(value).font(.system(size: 14, weight: .semibold, design: mono ? .monospaced : .default))
                .foregroundStyle(Color.textStrong).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.surface.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hairlineStrong))
        .accessibilityElement(children: .combine)
    }
}

// MARK: edit tab

private func keyPath(_ f: ProfileField) -> WritableKeyPath<Profile, String> {
    switch f {
    case .name: \.name
    case .hostname: \.config.hostname
    case .versionURL: \.config.versionURL
    case .assetURL: \.config.assetURL
    }
}

private struct EditForm: View {
    @Bindable var model: LauncherModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                if let banner = model.banner {
                    Text(banner).foregroundStyle(Color.offlineRed).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.offlineRed.opacity(0.1)))
                }
                Text("Editing. Changes apply when you press Save. Play is disabled meanwhile.")
                    .foregroundStyle(Color(hex: 0xE8D88A)).padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.warnYellow.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.warnYellow.opacity(0.35)))
                row(.name, label: "Name")
                row(.versionURL, label: "Server URL")
                Text("ADVANCED").font(.system(size: 11)).tracking(0.9).foregroundStyle(Color.textMuted).padding(.top, 6)
                row(.hostname, label: "Hostname")
                row(.assetURL, label: "Asset URL")
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
        .background(Color.bg)
    }

    private func row(_ field: ProfileField, label: String) -> some View {
        let kp = keyPath(field)
        let text = Binding<String>(get: { model.draft?[keyPath: kp] ?? "" }, set: { v in model.updateDraft { $0[keyPath: kp] = v } })
        let issue = model.issues[field]
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Text(label).foregroundStyle(Color.textMuted).frame(width: 120, alignment: .trailing)
                TextField(label, text: text).font(.system(size: 12, design: .monospaced))
                    .labelsHidden().accessibilityLabel(label)
                .fieldChrome(invalid: issue != nil)
            }
            if let issue { Text(issue.message).font(.caption).foregroundStyle(Color.offlineRed).padding(.leading, 132) }
        }
    }
}

// MARK: bottom bar + status bar

private struct BottomBar: View {
    @Bindable var model: LauncherModel

    var body: some View {
        ZStack {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.bundleURL.lastPathComponent).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.textStrong)
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        if model.bundle != nil { Text("✓ valid").foregroundStyle(Color.textMuted) }
                        else { Label("invalid", systemImage: "xmark").foregroundStyle(Color.offlineRed) }
                        Button("Change") { choose() }.buttonStyle(.plain).foregroundStyle(Color.primaryHi).disabled(model.isEditing)
                    }
                    .font(.system(size: 11))
                }
                .frame(width: 230, alignment: .leading)
                Spacer()
            }
            Button { Task { await model.play() } } label: {
                VStack(spacing: 1) {
                    Text("PLAY").font(.system(size: 16, weight: .bold)).tracking(1.6)
                    Text(model.isEditing ? "disabled while editing" : (model.selectedProfile?.name ?? "")).font(.system(size: 10)).opacity(0.75)
                }
            }
            .buttonStyle(PlayButtonStyle())
            .keyboardShortcut(model.isEditing ? nil : KeyboardShortcut.defaultAction)
            .disabled(model.playBlocker != nil || model.isLaunching || model.isPatching)
            .accessibilityLabel("Play")
        }
        .padding(.horizontal, 24).frame(height: 84).background(Color.surface)
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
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
            Text(model.status.text).foregroundStyle(model.status.kind == .error ? Color.offlineRed : .textBody).lineLimit(2)
            if model.status.offersAppManagementSettings {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(AppButtonStyle(kind: .secondary))
            }
            Spacer()
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color.surface)
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }
}

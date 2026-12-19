import LauncherCore
import SwiftUI

/// Which half of the main window is showing. Directory replaces the whole content area (no Play bar).
enum AppMode: Hashable { case servers, directory }

/// Servers | Directory switch at the top of the sidebar.
struct ModeSwitch: View {
    let mode: AppMode
    let select: (AppMode) -> Void

    var body: some View {
        HStack(spacing: 0) {
            segment("Servers", .servers)
            Rectangle().fill(Color.hairlineStrong).frame(width: 1)
            segment("Directory", .directory)
        }
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.bg))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.hairlineStrong))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
        .accessibilityElement(children: .contain)
    }

    private func segment(_ title: String, _ value: AppMode) -> some View {
        let on = mode == value
        return Button { select(value) } label: {
            Text(title).font(.system(size: 12, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.onPrimary : .textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(on ? Color.primaryTeal : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The Directory view: saved listings on the left, the open listing's servers on the right.
struct DirectoryView: View {
    @Bindable var model: LauncherModel
    let mode: AppMode
    let switchMode: (AppMode) -> Void
    let onAdded: () -> Void

    @State private var showAddListing = false
    @State private var confirmRemove = false
    @State private var entryToAdd: AddTarget?

    private struct AddTarget: Identifiable { let entry: ListingServer; let listingURL: String; var id: Int { entry.id } }

    private var removeTitle: String {
        "Remove “\(model.listings.selectedURL.map { model.listings.displayName(for: $0) } ?? "")”?"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 200)
            Rectangle().fill(Color.hairline).frame(width: 1)
            detail
        }
        .sheet(isPresented: $showAddListing) { AddListingSheet(model: model) }
        .sheet(item: $entryToAdd) { t in AddServerSheet(model: model, entry: t.entry, listingURL: t.listingURL, onAdded: onAdded) }
        .confirmationDialog(removeTitle, isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let u = model.listings.selectedURL { model.removeListing(u) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the listing from the launcher. Profiles you added from it stay.")
        }
    }

    // MARK: left

    private var sidebar: some View {
        VStack(spacing: 0) {
            SidebarBrand()
            ModeSwitch(mode: mode, select: switchMode)
            Text("LISTINGS").font(.system(size: 11)).tracking(0.9).foregroundStyle(Color.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            if model.listingURLs.isEmpty {
                Text("No listings.").font(.system(size: 12)).foregroundStyle(Color.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 6)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.listingURLs, id: \.self) { url in listingRow(url) }
                }
            }
            Rectangle().fill(Color.hairline).frame(height: 1)
            HStack(spacing: 2) {
                Button { showAddListing = true } label: { Label("Add listing", systemImage: "plus") }
                    .buttonStyle(AppButtonStyle(kind: .ghost)).disabled(model.listingURLs.count >= SettingsStore.maxListings)
                Spacer()
                Button { confirmRemove = true } label: { Image(systemName: "minus").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).foregroundStyle(Color.textMuted)
                    .disabled(model.listings.selectedURL == nil).accessibilityLabel("Remove listing")
            }
            .padding(6)
            Text(AppVersion.label(info: Bundle.main.infoDictionary))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 8)
                .accessibilityLabel("Version \(AppVersion.label(info: Bundle.main.infoDictionary))")
        }
        .background(Color.surface)
    }

    private func listingRow(_ url: String) -> some View {
        let selected = url == model.listings.selectedURL
        let outcome = model.listings.outcomes[url]
        let name = model.listings.displayName(for: url)
        let state = outcome == true ? "loaded" : outcome == false ? "couldn’t load" : "not opened"
        return Button { model.listings.select(url) } label: {
            HStack(spacing: 9) {
                listingDot(outcome)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).lineLimit(1).foregroundStyle(selected ? Color.textStrong : .textBody)
                    Text(verbatim: outcome == false ? "Couldn’t load" : (URLComponents(string: url)?.host ?? url))
                        .font(.system(size: 11)).foregroundStyle(Color.textMuted).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.raised : .clear)
            .overlay(alignment: .leading) { Rectangle().fill(selected ? Color.primaryTeal : .clear).frame(width: 3) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(name), \(state)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Loaded = filled circle, failed = circle with a cross, never opened = hollow. Shape differs, not only color.
    private func listingDot(_ outcome: Bool?) -> some View {
        switch outcome {
        case true?: StatusDot(symbol: .circle, tint: .online, label: "Listing loaded")
        case false?: StatusDot(symbol: .cross, tint: .offline, label: "Listing could not be loaded")
        case nil: StatusDot(symbol: .hollow, tint: .neutral, label: "Listing not opened")
        }
    }

    // MARK: right

    @ViewBuilder private var detail: some View {
        VStack(spacing: 0) {
            if let url = model.listings.selectedURL {
                header(url)
                switch model.listings.phase {
                case .idle, .fetching:
                    row {
                        StatusDot(symbol: .hollow, tint: .neutral, label: "Loading")
                        Text("Loading…").foregroundStyle(Color.textMuted)
                    }
                case .loaded(let listing):
                    if listing.servers.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            SparkAppIcon(size: 64).padding(.bottom, 8)
                            Text("This listing has no servers.").font(.system(size: 15)).foregroundStyle(Color.textStrong)
                            Text("Ask its owner to add some, then refresh.").foregroundStyle(Color.textMuted)
                            Button("Refresh") { model.listings.refresh() }.buttonStyle(AppButtonStyle(kind: .primary)).padding(.top, 10)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        ScrollView { VStack(spacing: 0) { ForEach(listing.servers) { serverRow($0) } } }
                    }
                case .failed(let e):
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Couldn’t load this listing").fontWeight(.semibold).foregroundStyle(Color.textStrong)
                            Text(e.message).foregroundStyle(Color.textStrong)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.offlineRed.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.offlineRed.opacity(0.6)))
                        .accessibilityElement(children: .combine)
                        Button { model.listings.refresh() } label: { Label("Retry", systemImage: "arrow.clockwise") }
                            .buttonStyle(AppButtonStyle(kind: .secondary))
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                }
                Spacer(minLength: 0)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GridPaper())
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            SparkAppIcon(size: 84).padding(.bottom, 8)
            Text(model.listingURLs.isEmpty ? "No listing selected" : "Select a listing").font(.system(size: 15)).foregroundStyle(Color.textStrong)
            Text(model.listingURLs.isEmpty
                 ? "A listing is a file someone hosts that names a set of servers.\nAdd one with a URL to see its servers here."
                 : "Pick a listing on the left to see its servers.")
                .multilineTextAlignment(.center).foregroundStyle(Color.textMuted)
            if model.listingURLs.isEmpty {
                Button("Add listing") { showAddListing = true }.buttonStyle(AppButtonStyle(kind: .primary)).padding(.top, 10)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func header(_ url: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: model.listings.displayName(for: url))
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong).lineLimit(1)
                Text(verbatim: caption(url)).font(.system(size: 11)).foregroundStyle(Color.textMuted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { model.listings.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .buttonStyle(AppButtonStyle(kind: .secondary)).disabled(model.listings.phase == .fetching)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }

    private func caption(_ url: String) -> String {
        if case .loaded(let l) = model.listings.phase { return "\(url) · \(l.servers.count) server\(l.servers.count == 1 ? "" : "s")" }
        return url
    }

    private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 24).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 1) }
    }

    private func serverRow(_ s: ListingServer) -> some View {
        let status = model.listings.statuses[s.id] ?? ServerStatus(state: .checking)
        let p = ServerStatusPresentation(status: status, hostname: s.config.hostname, checkedAt: nil, now: Date())
        return row {
            HStack(spacing: 12) {
                StatusDot(presentation: p)
                Text(verbatim: s.name).foregroundStyle(Color.textStrong).lineLimit(1).frame(width: 170, alignment: .leading)
                Text(p.label).foregroundStyle(Color.textMuted).font(.system(size: 12)).frame(width: 84, alignment: .leading)
                Text(p.latencyText).foregroundStyle(Color.textMuted).font(.system(size: 12, design: .monospaced)).frame(width: 64, alignment: .leading)
                Text(verbatim: p.hostText).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(s.name), \(p.accessibilityLabel), host \(p.hostText)"))
            Button("Add") { if let u = model.listings.selectedURL { entryToAdd = AddTarget(entry: s, listingURL: u) } }
                .buttonStyle(AppButtonStyle(kind: .secondary)).disabled(!model.canAddFromListing)
                .accessibilityLabel(Text(verbatim: "Add \(s.name)"))
        }
    }
}

// MARK: sheets

/// Add a listing URL. The one-time trust warning is part of this sheet; the fetch happens only after Add.
struct AddListingSheet: View {
    @Bindable var model: LauncherModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add listing").font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong)
            TextField("https://example.com/servers.json", text: $text)
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).fieldChrome(invalid: error != nil)
                .onSubmit { add() }
                .onChange(of: text) { _, _ in error = nil }
                .accessibilityLabel("Listing URL")
            if let error { Label(error, systemImage: "xmark").foregroundStyle(Color.offlineRed) }
            WarningBox {
                Text("⚠ ") + Text("This source can point the game at any server.").bold()
                    + Text(" Only add ones you trust. Opening a listing contacts every server in it. Nothing from your profiles is sent.")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(AppButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Add listing") { add() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .font(.system(size: 13)).padding(18).frame(width: 520).background(Color.surface).preferredColorScheme(.dark)
    }

    private func add() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        switch model.addListing(text) {
        case .added: dismiss()
        case .duplicate: error = "That listing is already saved."
        case .tooMany: error = "You can save up to \(SettingsStore.maxListings) listings. Remove one first."
        case .saveFailed: error = "Couldn’t save the listing."
        case .invalid(let e): error = e.message
        }
    }
}

/// Preview and confirm adding one listing entry as a profile. Saves through the same path as import.
struct AddServerSheet: View {
    @Bindable var model: LauncherModel
    let entry: ListingServer
    let listingURL: String
    let onAdded: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var nameOverride: String?
    @State private var saveError: String?

    private var base: ImportDraft { model.listings.draft(for: entry, existingNames: model.profiles.map(\.name)) }

    private var draft: ImportDraft {
        var d = base
        if let nameOverride { d.name = nameOverride }
        return d
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "Add “\(entry.name)” from \(model.listings.displayName(for: listingURL))")
                .font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(Color.textStrong).lineLimit(2)
            WarningBox {
                Text("⚠ This adds a profile that connects the game to this server. Only add servers you trust. From listing ")
                    + Text(verbatim: URLComponents(string: listingURL)?.host ?? listingURL).bold() + Text(".")
            }
            DraftPreview(draft: base, name: Binding(get: { nameOverride ?? base.name }, set: { nameOverride = $0 }),
                         nameEdited: nameOverride != nil)
            if let saveError { Text(saveError).foregroundStyle(Color.offlineRed) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(AppButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Add as new profile") { save() }.buttonStyle(AppButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .font(.system(size: 13)).padding(18).frame(width: 520).background(Color.surface).preferredColorScheme(.dark)
    }

    private func save() {
        switch model.saveImport(draft) {
        case .saved: onAdded(); dismiss()
        case .invalid(let issues): saveError = issues[.name]?.message ?? "Profile has invalid values."
        case .failed: saveError = "Couldn’t save the profile."
        }
    }
}

import Foundation

/// What the Play tab's client patching card shows, as plain values. No UI types.
/// Precedence: busy, failure, bound profile (installed or changed), offer, none.
public struct ClientPatchCard: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case none
        case offer
        case installed(build: Int)
        case changed(installedBuild: Int, newBuild: Int?)
        case failed(ClientSwapError)
        case busy
    }
    public enum Tint: Equatable, Sendable { case warning, ok, failure, neutral }
    /// A shape or mark per state so the status never rides on colour alone.
    public enum Symbol: Equatable, Sendable { case none, warning, ok, failure, working }
    public enum ButtonID: Equatable, Sendable { case apply, restore, review, retry, dismiss }
    public struct Button: Equatable, Sendable {
        public let title: String
        public let id: ButtonID
        public init(title: String, id: ButtonID) { self.title = title; self.id = id }
    }

    public let state: State
    public let title: String
    public let body: String
    public let note: String
    public let primary: Button?
    public let secondary: Button?
    public let tint: Tint
    public let symbol: Symbol
    public let buttonsDisabled: Bool
    public let accessibilityLabel: String
    /// Client patching never blocks Play: a failed or stale patch still launches.
    public var blocksPlay: Bool { false }

    /// - comparison: the server's build against the installed one.
    /// - patchPublished: the server manifest links a patch zip.
    /// - binding: the profile's approved patch for this server, if any.
    /// - marker: the patch currently installed in the bundle, if any.
    /// - staleness: how the server's current patch compares with the binding (bound profiles only).
    /// - swapError: the last swap failure, until the owner retries or dismisses it.
    /// - failedWhileRestoring: that failure came from Restore original, not from applying a patch.
    public init(comparison: ClientVersion.Comparison, patchPublished: Bool, binding: ClientBinding?, marker: ClientMarker?,
                staleness: PatchStaleness?, swapError: ClientSwapError?, busy: Bool, failedWhileRestoring: Bool = false) {
        func make(_ state: State, _ title: String, _ body: String, _ note: String = "", primary: Button? = nil, secondary: Button? = nil,
                  tint: Tint, symbol: Symbol, label: String, disabled: Bool = false) -> ClientPatchCard {
            ClientPatchCard(state: state, title: title, body: body, note: note, primary: primary, secondary: secondary,
                            tint: tint, symbol: symbol, buttonsDisabled: disabled,
                            accessibilityLabel: ([label, title, body, note].filter { !$0.isEmpty }).joined(separator: ". "))
        }
        let restore = Button(title: "Restore original", id: .restore)

        if busy {
            self = make(.busy, "Applying…", "", tint: .neutral, symbol: .working, label: "Working", disabled: true)
        } else if let swapError {
            let (body, retry) = Self.failureCopy(swapError)
            self = make(.failed(swapError), failedWhileRestoring ? "Original files could not be restored" : "Client patch could not be applied", body,
                        primary: retry ? Button(title: "Try again", id: .retry) : nil,
                        secondary: Button(title: "Dismiss", id: .dismiss),
                        tint: .failure, symbol: .failure, label: "Failure")
        } else if let binding {
            switch staleness {
            case .newBuild(let n)?:
                self = make(.changed(installedBuild: binding.build, newBuild: n), "The server changed its client patch",
                            "Build \(binding.build) is installed, but the server now publishes build \(n).",
                            "Your installed patch keeps working until you review the new one. Play is not blocked.",
                            primary: Button(title: "Review new patch…", id: .review), secondary: restore,
                            tint: .warning, symbol: .warning, label: "Warning")
            case .hashChanged?:
                self = make(.changed(installedBuild: binding.build, newBuild: nil), "The server changed its client patch",
                            "Build \(binding.build) is installed, but the server now publishes different files for it.",
                            "Your installed patch keeps working until you review the new one. Play is not blocked.",
                            primary: Button(title: "Review new patch…", id: .review), secondary: restore,
                            tint: .warning, symbol: .warning, label: "Warning")
            default:
                let installed = marker?.zipSHA256 == binding.zipSHA256
                self = make(.installed(build: binding.build),
                            installed ? "Client patch installed (build \(binding.build))" : "Client patch ready (build \(binding.build))",
                            "Play uses the patched client for this server and switches back automatically for other servers.",
                            secondary: restore, tint: .ok, symbol: .ok, label: "OK")
            }
        } else if patchPublished, case .mismatch(let server, let installed) = comparison, server > installed {
            self = make(.offer, "Client version mismatch", "Server expects build \(server), you have \(installed).",
                        "This server publishes a client patch. Play still works, but the game may not run without it.",
                        primary: Button(title: "Apply server patch…", id: .apply), tint: .warning, symbol: .warning, label: "Warning")
        } else {
            self = make(.none, "", "", tint: .neutral, symbol: .none, label: "")
        }
    }

    private init(state: State, title: String, body: String, note: String, primary: Button?, secondary: Button?, tint: Tint,
                 symbol: Symbol, buttonsDisabled: Bool, accessibilityLabel: String) {
        self.state = state; self.title = title; self.body = body; self.note = note
        self.primary = primary; self.secondary = secondary; self.tint = tint; self.symbol = symbol
        self.buttonsDisabled = buttonsDisabled; self.accessibilityLabel = accessibilityLabel
    }

    /// Copy per failure, and whether trying again can help.
    static func failureCopy(_ e: ClientSwapError) -> (String, Bool) {
        switch e {
        case .gameRunning: return ("The game is running. Quit it and try again.", true)
        case .verifyFailed: return ("The patch failed its safety check, so no game files were changed.", true)
        case .missingVariant: return ("This profile's client patch isn't saved on this Mac. Apply the server patch again.", true)
        case .io: return ("Couldn't change the game files (I/O error). The original files were restored.", true)
        case .originalsUnknown: return ("Original game files were not saved, so the patch can't be undone here. Reinstall the game to get them.", false)
        case .journalUnreadable: return ("An interrupted client change couldn't be undone. Reinstall the game to get the stock files back.", false)
        case .busy: return ("Another copy of the launcher is changing the game files. Try again in a moment.", true)
        }
    }
}

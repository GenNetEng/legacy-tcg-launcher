import Foundation

/// Which button Return triggers. Both sheets default to Cancel: nothing happens on a stray Return.
public enum SheetDefault: Equatable, Sendable { case cancel, confirm }

/// Text of the consent dialog shown before a server patch is stored or installed. Plain values, no UI types.
public struct ConsentSheet: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public let label: String
        public let value: String
    }
    public let title: String
    public let intro: String
    public let rows: [Row]
    public let footer: String
    public let cancelTitle = "Cancel"
    public let confirmTitle = "Apply patch"
    public let defaultAction = SheetDefault.cancel
    public let accessibilityLabel: String

    public init(offer: PatchOffer) {
        let host = offer.sourceURL.host ?? "this server"
        title = "Apply client patch from \(host)?"
        intro = "Client patching replaces the game's own program files with files published by this server's operator. "
            + "The patch is not from the game's publisher and it runs with your account's permissions. "
            + "Only continue if you trust this server. You can restore the original files at any time."
        rows = [
            Row(label: "Server", value: host),
            Row(label: "Download", value: offer.sourceURL.absoluteString),
            Row(label: "Build", value: String(offer.build)),
            Row(label: "SHA-256", value: offer.patch.zipSHA256),
            Row(label: "Replaces", value: offer.patch.files.map(\.path).joined(separator: "\n")),
        ]
        footer = "Your decks and account data are not copied or separated: the patched and original game share them."
        accessibilityLabel = "\(title) Build \(offer.build), \(offer.patch.files.count) files. Cancel is the default; Apply patch installs it."
    }
}

/// Text of the restore confirmation.
public struct RestoreSheet: Equatable, Sendable {
    public let title = "Restore the original game files?"
    public let body: String
    public let cancelTitle = "Cancel"
    public let confirmTitle = "Restore original"
    public let defaultAction = SheetDefault.cancel
    public let accessibilityLabel: String

    public init(fileCount: Int?) {
        let files: String
        switch fileCount {
        case 1?: files = "The 1 patched file goes back"
        case let n?: files = "The \(n) patched files go back"
        case nil: files = "The patched files go back"
        }
        body = "\(files) to the originals the launcher saved before patching. "
            + "This server's profile will no longer work until you apply its patch again."
        accessibilityLabel = "\(title) \(body) Cancel is the default; Restore original puts the files back."
    }
}

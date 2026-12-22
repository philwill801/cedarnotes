import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

@MainActor
struct BackupRouteView: View {
    @EnvironmentObject private var state: AppState
    @State private var recoveryCode = ""
    @State private var confirm = ""
    @State private var status = ""
    @State private var busy = false
    @State private var archive: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Encrypted library backup").font(.title2.weight(.semibold))
                Text("Includes notes, encrypted audio and images. Connected accounts and settings are not copied. Keep the recovery key separate from the backup. Restore only into a fresh Mac profile.")
                if archive == nil {
                    if !recoveryCode.isEmpty {
                        Text(recoveryCode).font(.body.monospaced()).textSelection(.enabled)
                        SecureField("Paste the recovery key back to confirm it", text: $confirm)
                        Button("Save encrypted backup…", action: save).disabled(busy || confirm != recoveryCode)
                    }
                    Button("Generate recovery key") { recoveryCode = EncryptedLibraryBackup.makeCode(); confirm = "" }.disabled(busy)
                    Button("Verify a backup…") {
                        archive = BackupFilePanels.choose(); confirm = ""; recoveryCode = ""; status = ""
                    }.disabled(busy)
                } else {
                    SecureField("Backup recovery key", text: $confirm)
                    Button("Verify archive", action: verify).disabled(busy || confirm.isEmpty)
                    Button("Back") { archive = nil; confirm = ""; status = "" }.disabled(busy)
                }
                if !status.isEmpty { Text(status).textSelection(.enabled).font(.callout) }
                Divider().padding(.vertical, 6)
                LocalLibraryRecoveryView()
            }.padding(16).frame(maxWidth: 650, alignment: .leading)
        }
    }

    private func save() {
        guard state.canBackUpLibrary else { status = "Wait until CedarNotes has finished recording or processing."; return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "CedarNotes.\(EncryptedLibraryBackup.suffix)"
        panel.allowedContentTypes = [BackupFilePanels.type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard state.takeLibraryBackupLock() else { status = "Wait until CedarNotes has finished recording or processing."; return }
        guard let key = DatabaseKey.loadOrCreate() else { state.releaseLibraryBackupLock(); status = "Library key unavailable."; return }
        let code = recoveryCode
        busy = true
        Task {
            defer { busy = false; state.releaseLibraryBackupLock() }
            do {
                let fm = FileManager.default
                let scratch = fm.temporaryDirectory.appendingPathComponent("cedarnotes-backup-\(UUID())")
                try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: scratch) }
                let snap = scratch.appendingPathComponent("snapshot.sqlite")
                try Database.shared.copyForBackup(to: snap, key: key)
                let root = Database.storageDirectory()
                let count = try await Task.detached(priority: .utility) {
                    guard EncryptedLibraryBackup.verifyDB(url: snap, key: key) else { throw BackupContents.Failure.invalidDatabase }
                    let contents = try EncryptedLibraryBackup.package(database: Data(contentsOf: snap), mediaRoot: root, libraryKey: key)
                    let bytes = try EncryptedLibraryBackup.encode(contents, code: code)
                    _ = try EncryptedLibraryBackup.read(bytes, code: code)
                    guard !fm.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
                    let temp = url.deletingLastPathComponent().appendingPathComponent(".cedarnotes-backup-\(UUID())")
                    defer { try? fm.removeItem(at: temp) }
                    try bytes.write(to: temp, options: .withoutOverwriting)
                    _ = try EncryptedLibraryBackup.read(BackupFilePanels.read(temp), code: code)
                    try fm.moveItem(at: temp, to: url)
                    return contents.media.count
                }.value
                status = "Verified backup saved with \(count) media files."
                confirm = ""; recoveryCode = ""
            } catch { status = "Backup not saved: \(error.localizedDescription)" }
        }
    }
    private func verify() {
        guard let archive else { return }
        let code = confirm
        busy = true
        Task {
            defer { busy = false; confirm = "" }
            do {
                let count = try await Task.detached(priority: .utility) {
                    let checked = try EncryptedLibraryBackup.read(BackupFilePanels.read(archive), code: code)
                    let stage = try checked.stage(in: FileManager.default.temporaryDirectory, verify: EncryptedLibraryBackup.verifyDB)
                    defer { try? FileManager.default.removeItem(at: stage) }
                    return checked.media.count
                }.value
                status = "Backup verified with \(count) media files. Your library was not changed."
            } catch { status = error.localizedDescription }
        }
    }
}

/// Separate from portable backups: this keeps an existing library unlockable
/// when a changed build no longer matches its old macOS Keychain partition.
@MainActor
private struct LocalLibraryRecoveryView: View {
    @EnvironmentObject private var state: AppState
    @State private var code = ""
    @State private var confirmation = ""
    @State private var message = ""
    @State private var processing = false
    @State private var configured = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local library recovery").font(.headline)
            Text("Optional: keep a separate encrypted copy of the existing library key on this Mac. Once enabled, CedarNotes asks for this code at launch. If you lose it, you can try the original key in macOS Keychain. This does not change your Keychain item or replace a full backup.")
            if configured {
                Text("A local recovery copy exists. It won't be replaced here.").font(.callout)
            } else if code.isEmpty {
                Button("Set up local recovery") { code = LibraryRecovery.newCode(); message = "" }
                    .disabled(!state.canBackUpLibrary || processing)
                    .accessibilityIdentifier("libraryRecoveryBegin")
            } else {
                Text("Save this code somewhere you can reach without CedarNotes. It won't be shown again here.")
                    .font(.callout)
                Text(code).font(.body.monospaced()).textSelection(.enabled)
                    .accessibilityIdentifier("libraryRecoveryNewCode")
                SecureField("Re-enter the saved CedarNotes code", text: $confirmation)
                    .accessibilityIdentifier("libraryRecoveryConfirm")
                    .disabled(processing)
                HStack {
                    Button("Enable local recovery", action: enable)
                        .disabled(processing || confirmation != code || !state.canBackUpLibrary)
                        .accessibilityIdentifier("libraryRecoveryEnable")
                    Button("Cancel") { code = ""; confirmation = ""; message = "" }
                        .disabled(processing)
                }
            }
            if processing { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.callout).accessibilityIdentifier("libraryRecoverySetupStatus") }
        }
        .onAppear {
            if case .present = LibraryRecovery.configuration(in: Database.storageDirectory()) { configured = true }
        }
        .onDisappear { if !processing { code = ""; confirmation = "" } }
    }

    private func enable() {
        guard confirmation == code, LibraryRecovery.isValidCode(code), state.takeLibraryBackupLock() else { return }
        let submitted = code
        confirmation = ""
        processing = true
        Task {
            defer { state.releaseLibraryBackupLock(); processing = false }
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory.appendingPathComponent("cedarnotes-recovery-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? fm.removeItem(at: scratch) }
                let snapshot = scratch.appendingPathComponent("snapshot.sqlite")
                let key = try Database.shared.stageRecoverySnapshot(to: snapshot)
                let root = Database.storageDirectory()
                try await Task.detached(priority: .utility) {
                    try LibraryRecovery.create(code: submitted, existingKey: key, verifiedSnapshot: snapshot, in: root)
                }.value
                code = ""
                configured = true
                message = "Local recovery enabled. Restart CedarNotes when you're ready to try your saved code."
            } catch {
                message = "Local recovery was not set up. Your existing recovery copy, library and Keychain item were not replaced."
            }
        }
    }
}

enum BackupFilePanels {
    static let type = UTType(filenameExtension: EncryptedLibraryBackup.suffix) ?? .data
    @MainActor static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func read(_ url: URL) throws -> Data {
        let p = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard p.isRegularFile == true, p.isSymbolicLink != true, let size = p.fileSize,
              size <= BackupContents.maximumArchiveBytes else { throw BackupContents.Failure.invalid }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
    @MainActor static func offerFreshRestore() {
        guard CommandLine.arguments.contains("--restore-backup") || NSEvent.modifierFlags.contains(.option),
              ProcessInfo.processInfo.environment["CEDARNOTES_DB_DIR"] == nil else { return }
        let target = Database.storageDirectory()
        guard !FileManager.default.fileExists(atPath: target.path) else { alert("A library already exists. No files were changed."); return }
        guard !FreshRestoreJournal.isPending(for: target) else {
            alert(BackupContents.Failure.restoreInterrupted.localizedDescription); return
        }
        guard let source = choose() else { return }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 25))
        let prompt = NSAlert(); prompt.messageText = "Verify library backup"; prompt.accessoryView = field
        prompt.addButton(withTitle: "Verify"); prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { return }
        let code = field.stringValue; field.stringValue = ""
        do {
            let bytes = try read(source)
            let decoded = try EncryptedLibraryBackup.read(bytes, code: code)
            let stage = try decoded.stage(in: FileManager.default.temporaryDirectory, verify: EncryptedLibraryBackup.verifyDB)
            try FileManager.default.removeItem(at: stage)
            let confirm = NSAlert()
            confirm.messageText = "Restore verified backup to this fresh profile?"
            confirm.informativeText = "Created \(decoded.created.formatted()). Includes \(decoded.media.count) media files. This will create a local library and save its key in Keychain."
            confirm.addButton(withTitle: "Restore"); confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            guard SHA256.hash(data: bytes) == SHA256.hash(data: try read(source)) else { throw BackupContents.Failure.changedArchive }
            try FreshLibraryRestore.install(contents: decoded, target: target,
                                            addKeyIfAbsent: DatabaseKey.addRestoreKeyIfAbsent, removeKeyIfEqual: DatabaseKey.removeRestoreKeyIfEqual,
                                            verify: EncryptedLibraryBackup.verifyDB)
            alert("Verified library restored. Connected accounts and settings were not copied.")
        } catch { alert("Library not restored: \(error.localizedDescription)") }
    }
    private static func alert(_ message: String) {
        let a = NSAlert(); a.messageText = message; a.runModal()
    }
}

import Foundation

/// The one Google account a data folder uses. Never guessed from the Keychain: with two accounts signed in,
/// a guess could show real mail in a demo, or point the mail watch at the wrong mailbox.
public struct AccountPin {
    public let dataDir: URL
    public init(dataDir: URL) { self.dataDir = dataDir }

    public var file: URL { dataDir.appendingPathComponent("google_account") }
    public var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// nil when missing, unreadable, not UTF-8, or not a plain address (a damaged pin is never used).
    public func current() -> String? {
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { return nil }
        let address = PyText.strip(text)
        return PyText.isPlain(address) ? address : nil
    }

    /// Atomic replace; the new file is created 0600 so it is never readable by others, even briefly.
    public func pin(_ address: String) throws {
        guard PyText.isPlain(address) else { throw MailError("That is not a valid account address.") }
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fresh = dataDir.appendingPathComponent("google_account.tmp")
        unlink(fresh.path)
        let fd = open(fresh.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw MailError("Could not create the account file.") }
        let bytes = Array(address.utf8)
        let written = write(fd, bytes, bytes.count)
        close(fd)
        guard written == bytes.count, rename(fresh.path, file.path) == 0 else {
            unlink(fresh.path)
            throw MailError("Could not write the account file.")
        }
    }
}

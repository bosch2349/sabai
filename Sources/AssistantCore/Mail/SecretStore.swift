import Foundation

public protocol SecretStore {
    func get(service: String, account: String) -> String?
    func set(service: String, account: String, value: String) throws
    /// Removes one item; an item that is not there is not an error.
    func delete(service: String, account: String) throws
}

/// Runs a program with optional stdin; returns exit status and stdout. Injected so tests never reach the real Keychain.
public typealias ProcessRunner = (_ launchPath: String, _ args: [String], _ stdin: String?) -> (status: Int32, stdout: String)

/// The Keychain through /usr/bin/security, exactly as the Python scan does: existing items stay readable without a prompt.
public struct SecurityCLIKeychain: SecretStore {
    private let run: ProcessRunner
    public init(run: @escaping ProcessRunner = SecurityCLIKeychain.systemRun) { self.run = run }

    public func get(service: String, account: String) -> String? {
        let out = run("/usr/bin/security", ["find-generic-password", "-s", service, "-a", account, "-w"], nil)
        return out.status == 0 ? PyText.strip(out.stdout) : nil
    }

    /// The secret goes in on stdin (`security -i`), hex-encoded, never in argv where `ps` could see it.
    public func set(service: String, account: String, value: String) throws {
        guard PyText.isPlain(service), PyText.isPlain(account) else {
            throw MailError("keychain service/account must be plain")   // they share a command line with -X
        }
        let command = "add-generic-password -U -s \(service) -a \(account) -X \(PyText.hex(Array(value.utf8)))\n"
        guard run("/usr/bin/security", ["-i"], command).status == 0 else { throw MailError("Saving to the Keychain failed.") }
        if get(service: service, account: account) != value {   // security -i exits 0 even when a command inside it fails
            throw MailError("Saving to the Keychain failed.")
        }
    }

    public func delete(service: String, account: String) throws {
        guard PyText.isPlain(service), PyText.isPlain(account) else { throw MailError("keychain service/account must be plain") }
        let status = run("/usr/bin/security", ["delete-generic-password", "-s", service, "-a", account], nil).status
        guard status == 0 || status == 44 else { throw MailError("Removing from the Keychain failed.") }   // 44: nothing to delete. A locked Keychain also answers nothing to the read below
        if get(service: service, account: account) != nil { throw MailError("Removing from the Keychain failed.") }
    }

    private final class Box {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) { lock.lock(); data.append(chunk); lock.unlock() }
        func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    /// How long, after the program exits, to wait for its output to close (a child may keep the pipe open).
    nonisolated(unsafe) static var drainSeconds = 2.0

    /// Runs the program for at most 30 s, input and output included. The exit handler is set before run(), as in
    /// ToolProcess: waitUntilExit() can miss the exit off the main thread. A write to a process that already quit
    /// must not kill the app. Output that does not close in time is a failure, never a shortened value.
    public static func systemRun(_ path: String, _ args: [String], _ stdin: String?) -> (status: Int32, stdout: String) {
        signal(SIGPIPE, SIG_IGN)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0), read = DispatchSemaphore(value: 0), box = Box()
        process.terminationHandler = { _ in exited.signal() }
        output.fileHandleForReading.readabilityHandler = { handle in   // event driven: no thread sits blocked on the pipe
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; read.signal() } else { box.append(chunk) }
        }
        do { try process.run() } catch { output.fileHandleForReading.readabilityHandler = nil; return (127, "") }
        DispatchQueue.global().async {   // a program that never reads its input must not block the caller
            try? input.fileHandleForWriting.write(contentsOf: Data((stdin ?? "").utf8))
            try? input.fileHandleForWriting.close()
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        guard exited.wait(timeout: .now() + 30) == .success else { process.terminate(); return (124, "") }
        guard read.wait(timeout: .now() + drainSeconds) == .success else { return (125, "") }
        return (process.terminationStatus, String(decoding: box.snapshot(), as: UTF8.self))
    }
}

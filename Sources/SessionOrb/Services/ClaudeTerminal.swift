import Foundation
import Darwin

/// Resolve a local Claude UUID at click time. Never take a command, path, TTY
/// or iTerm session identifier from an unauthenticated webhook.
enum ClaudeTerminal {
    struct Record: Decodable {
        let sessionId: UUID
        let pid: Int32
        let procStart: String
    }

    struct Pane: Decodable {
        let id: String
        let tty: String?
        let is_tmux: Bool?
    }

    static func foregroundTTY(pid: Int32, procStart: String) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.e_tpgid == info.pbi_pgid else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let executable = String(cString: path)
        guard executable.hasSuffix("/claude") || executable.contains("/claude/versions/") else { return nil }

        // Claude stores the UTC process start stamp with second precision.
        let date = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let stamp = procStart.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard formatter.string(from: date) == stamp else { return nil }

        var device = [CChar](repeating: 0, count: 128)
        guard devname_r(dev_t(bitPattern: info.e_tdev), S_IFCHR, &device, Int32(device.count)) != nil else { return nil }
        return "/dev/" + String(cString: device)
    }

    static func terminal(for id: UUID, directory: URL,
                         lookup: (Int32, String) -> String? = foregroundTTY) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var match: String?
        for file in files where file.hasSuffix(".json") {
            guard let pid = Int32(file.dropLast(5)), pid > 0,
                  let data = try? Data(contentsOf: directory.appendingPathComponent(file)),
                  let row = try? JSONDecoder().decode(Record.self, from: data),
                  row.pid == pid, row.sessionId == id,
                  let tty = lookup(pid, row.procStart) else { continue }
            guard match == nil else { return nil }
            match = tty
        }
        return match
    }

    static func pane(for tty: String, in data: Data) -> String? {
        guard tty.hasPrefix("/dev/ttys"),
              let panes = try? JSONDecoder().decode([Pane].self, from: data) else { return nil }
        let matches = panes.filter { $0.tty == tty }
        guard matches.count == 1, let match = matches.first, match.is_tmux == false,
              UUID(uuidString: match.id) != nil else { return nil }
        return match.id
    }

    // Called on a background queue. Only run the bundled CLI with fixed arguments.
    private static func it2(_ arguments: [String]) -> Data? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/Applications/iTerm.app/Contents/Resources/utilities/it2")
        task.arguments = arguments
        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if task.isRunning { task.terminate() }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? data : nil
    }

    static func focus(_ id: UUID, current: () -> Bool) -> Bool {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
        guard let tty = terminal(for: id, directory: directory),
              let data = it2(["session", "list", "--json"]), let paneID = pane(for: tty, in: data),
              terminal(for: id, directory: directory) == tty, current() else { return false }
        guard it2(["session", "focus", paneID]) != nil, current() else { return false }
        return it2(["app", "activate"]) != nil
    }
}

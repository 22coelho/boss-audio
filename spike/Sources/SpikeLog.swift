import Foundation

final class SpikeLog {
    static let shared = SpikeLog()

    let fileURL: URL
    var sink: ((String) -> Void)?

    private let handle: FileHandle?

    private init() {
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        fileURL = logs.appendingPathComponent("BossAudioSpike.log")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: fileURL)
    }

    func log(_ message: String) {
        let line = "[\(Self.timestamp())] \(message)"
        print(line)
        sink?(line)
        if let data = (line + "\n").data(using: .utf8) {
            handle?.write(data)
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}

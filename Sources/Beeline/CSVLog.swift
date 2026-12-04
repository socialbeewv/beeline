import Foundation

/// Append-only CSV file. Everything stays on this Mac.
final class CSVLog {
    let url: URL

    init(url: URL, header: String) {
        self.url = url
        if !FileManager.default.fileExists(atPath: url.path) {
            try? (header + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func append(_ fields: [String]) {
        let line = fields
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            .joined(separator: ",") + "\n"
        guard let data = line.data(using: .utf8) else { return }
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            NSLog("Beeline: couldn't write \(url.lastPathComponent): \(error)")
        }
    }
}

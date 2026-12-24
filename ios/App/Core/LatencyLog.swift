import Foundation

/// Appends one JSON line per utterance to a dated file in Documents.
actor LatencyLog {
    private let folder: URL

    init(folder: URL = .documentsDirectory) { self.folder = folder }

    func append(_ record: LatencyRecord) throws {
        let day = record.loggedAt.formatted(.verbatim(
            "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let file = folder.appending(path: "latency-\(day).jsonl")
        var line = try Self.encoder.encode(record)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: file.path) {
            // The default protection would block writes while the phone is locked.
            try Data().write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// Newest first.
    func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("latency-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func records(in files: [URL]) -> [LatencyRecord] {
        files.flatMap { file in
            ((try? Data(contentsOf: file)) ?? Data()).split(separator: 0x0A)
                .compactMap { try? Self.decoder.decode(LatencyRecord.self, from: $0) }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

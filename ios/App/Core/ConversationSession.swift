import Foundation

/// One Start-to-Stop conversation, or one slice made with New session.
/// Lives only in memory: nothing here is written to disk, defaults, or the cloud.
struct ConversationSession: Identifiable, Equatable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    let pair: LanguagePair
    let isReversed: Bool
    var lines: [AppModel.Line]

    var source: Language { isReversed ? pair.second : pair.first }
    var target: Language { isReversed ? pair.first : pair.second }
    var isOpen: Bool { endedAt == nil }
    var languagePairLabel: String { "\(source.name) → \(target.name)" }

    var shareText: String {
        var parts = [
            languagePairLabel,
            "Started \(startedAt.formatted(date: .abbreviated, time: .shortened))",
        ]
        if lines.isEmpty {
            parts.append("Nothing was said.")
        } else {
            for line in lines {
                parts.append(line.source)
                if !line.translation.isEmpty { parts.append(line.translation) }
            }
        }
        return parts.joined(separator: "\n")
    }
}

/// Sessions from this app launch. A new `AppModel` starts empty.
@MainActor
@Observable
final class SessionStore {
    private(set) var sessions: [ConversationSession] = []

    /// Pipeline IDs restart on every Start, so each phrase is keyed by run and pipeline ID.
    private var owners: [PhraseKey: UUID] = [:]
    private var displayIDs: [PhraseKey: Int] = [:]
    private var run = 0

    var current: ConversationSession? { sessions.last { $0.isOpen } }

    func beginPipeline() { run += 1 }

    func begin(pair: LanguagePair, isReversed: Bool, at date: Date = .now) {
        // Resume after an interruption reuses the open session only while the pair and direction match.
        // The picker and Swap stay enabled while paused, and restart() does not run then.
        if let open = current, open.pair != pair || open.isReversed != isReversed {
            endCurrent(at: date)
        }
        guard current == nil else { return }
        sessions.append(ConversationSession(
            id: UUID(), startedAt: date, pair: pair, isReversed: isReversed, lines: []))
    }

    func heard(pipelineID: Int, text: String, displayID: Int) {
        guard let index = sessions.lastIndex(where: { $0.isOpen }) else { return }
        let key = PhraseKey(run: run, pipelineID: pipelineID)
        owners[key] = sessions[index].id
        displayIDs[key] = displayID
        sessions[index].lines.append(AppModel.Line(id: displayID, source: text))
    }

    func translated(pipelineID: Int, text: String) {
        guard let location = location(of: pipelineID) else { return }
        sessions[location.session].lines[location.line].translation = text
    }

    func line(pipelineID: Int) -> AppModel.Line? {
        guard let location = location(of: pipelineID) else { return nil }
        return sessions[location.session].lines[location.line]
    }

    /// Closes the open session and opens a new one. The microphone is not involved.
    func split(pair: LanguagePair, isReversed: Bool, at date: Date = .now) {
        endCurrent(at: date)
        begin(pair: pair, isReversed: isReversed, at: date)
    }

    func endCurrent(at date: Date = .now) {
        guard let index = sessions.lastIndex(where: { $0.isOpen }) else { return }
        sessions[index].endedAt = date
    }

    private func location(of pipelineID: Int) -> (session: Int, line: Int)? {
        let key = PhraseKey(run: run, pipelineID: pipelineID)
        guard let sessionID = owners[key], let displayID = displayIDs[key],
              let session = sessions.firstIndex(where: { $0.id == sessionID }),
              let line = sessions[session].lines.lastIndex(where: { $0.id == displayID })
        else { return nil }
        return (session, line)
    }

    private struct PhraseKey: Hashable {
        var run: Int
        var pipelineID: Int
    }
}

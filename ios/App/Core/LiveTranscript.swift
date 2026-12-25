import Foundation

/// The transcript on the conversation screen.
///
/// Clear empties it without touching recognition or translation. Leftover partials from the
/// phrase that was on screen are dropped until that phrase is finalized, so old text cannot
/// come back. Lines that were wiped stay wiped even if their translation is still arriving.
struct LiveTranscript: Equatable {
    private(set) var lines: [AppModel.Line] = []
    private(set) var partial = ""

    /// Pipeline IDs restart at 1 on every Start. Display IDs keep growing.
    private var lineOffset = 0
    private var lastAssignedID = 0
    private var pipelineIDsOnScreen: Set<Int> = []
    private var hiddenPipelineIDs: Set<Int> = []
    /// After Clear, ignore partials of the phrase that was already showing.
    private var dropPartialsUntilHeard = false

    var isEmpty: Bool { lines.isEmpty && partial.isEmpty }

    mutating func beginPipeline() {
        pipelineIDsOnScreen = []
        hiddenPipelineIDs = []
        dropPartialsUntilHeard = false
    }

    mutating func applyPartial(_ text: String) {
        guard !dropPartialsUntilHeard else { return }
        partial = text
    }

    /// Records a finalized phrase. Returns the display line, or nil if Clear already hid it.
    @discardableResult
    mutating func applyHeard(pipelineID: Int, text: String) -> AppModel.Line? {
        dropPartialsUntilHeard = false
        partial = ""
        if pipelineID == 1 { lineOffset = lastAssignedID }
        let line = AppModel.Line(id: lineOffset + pipelineID, source: text)
        lastAssignedID = max(lastAssignedID, line.id)
        pipelineIDsOnScreen.insert(pipelineID)
        guard !hiddenPipelineIDs.contains(pipelineID) else { return nil }
        lines.append(line)
        if lines.count > 200 { lines.removeFirst() }
        return line
    }

    mutating func applyTranslated(pipelineID: Int, text: String) {
        guard !hiddenPipelineIDs.contains(pipelineID) else { return }
        guard let index = lines.lastIndex(where: { $0.id == lineOffset + pipelineID }) else { return }
        lines[index].translation = text
    }

    func displayID(for pipelineID: Int) -> Int { lineOffset + pipelineID }

    func line(for pipelineID: Int) -> AppModel.Line? {
        lines.last { $0.id == lineOffset + pipelineID }
    }

    /// Wipes the screen. Listening and any translation already in flight keep going.
    mutating func clear() {
        if !partial.isEmpty { dropPartialsUntilHeard = true }
        hiddenPipelineIDs.formUnion(pipelineIDsOnScreen)
        pipelineIDsOnScreen = []
        lines = []
        partial = ""
    }

    mutating func clearPartial() { partial = "" }
}

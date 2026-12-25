import Foundation

/// Captions seam. The captions branch (`phase1-display-captions`, PR #2) is not on this branch,
/// and this file does not import or call any captions code.
///
/// Clear and New session call `AppModel.onTranscriptReset`. After a rebase onto the captions
/// branch, blank the glasses lens with a one-line hookup, for example in `AppModel.init`:
///
///     onTranscriptReset = { [weak self] in self?.captions.blank() }
///
/// Add `blank()` on `CaptionController` to drop the phrases currently on the lens. Until that
/// hookup exists, the closure stays nil and Clear / New session only wipe the phone screen.
extension AppModel {
    func notifyTranscriptReset() { onTranscriptReset?() }
}

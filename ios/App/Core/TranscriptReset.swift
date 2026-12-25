import Foundation

/// Clear and New session call `AppModel.onTranscriptReset`, which `AppModel.init` connects to
/// `CaptionController.blank()`, so that the glasses lens empties together with the phone screen.
extension AppModel {
    func notifyTranscriptReset() { onTranscriptReset?() }
}

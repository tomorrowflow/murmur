import AppKit

/// "Add to Murmur Dictionary" in the Services menu (right-click selected text in any app):
/// opens Settings → Dictionary with the selection filled in as "Write as".
final class DictionaryService: NSObject {
    static let shared = DictionaryService()

    @objc func addToDictionary(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        DispatchQueue.main.async {
            PersonalDictionaryStore.shared.pendingWritten = String(text.prefix(200))
            (NSApp.delegate as? AppDelegate)?.showSettings(page: .dictionary)
        }
    }
}

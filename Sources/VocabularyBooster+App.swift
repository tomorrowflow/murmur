import Foundation
import SharedModels

extension VocabularyBooster {
    /// The Dictionary's words for this transcription, or none when the boost is off or not downloaded.
    static var dictionaryTerms: [Term] {
        let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
        guard enabled, isDownloaded else { return [] }
        return PersonalDictionary.boostTerms(PersonalDictionaryStore.snapshot)
    }
}

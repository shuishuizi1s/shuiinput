import Foundation

public protocol InputEngineProtocol: AnyObject {
    var activeSchemaID: String? { get }
    var isReady: Bool { get }
    /// Whether T9 mode should bypass this engine and run directly on the standalone `Mandarin.t9` decoder.
    var prefersStandaloneT9: Bool { get }

    func startIfNeeded()
    func selectSchema(_ schemaID: String) -> Bool
    @discardableResult
    func warmUpSchema(_ schemaID: String) -> Bool
    func setOption(_ option: String, value: Bool)
    func setPrecedingContext(_ text: String)
    func processASCII(_ scalar: UInt32) -> CompositionState
    func replaceComposition(with asciiString: String) -> CompositionState
    func processBackspace() -> CompositionState
    func selectCandidate(at index: Int) -> CompositionState
    func fetchCandidates(offset: Int, limit: Int) -> [Candidate]
    func commitComposition() -> String?
    func clearComposition()
    func handleMemoryWarning()
    func syncUserDictionary()
    func flushUserDictionaryIfNeeded()
}

public extension InputEngineProtocol {
    var prefersStandaloneT9: Bool { false }
    func setOption(_ option: String, value: Bool) {}
    func setPrecedingContext(_ text: String) {}
    func flushUserDictionaryIfNeeded() {}

    @discardableResult
    func warmUpSchema(_ schemaID: String) -> Bool {
        selectSchema(schemaID)
    }
}

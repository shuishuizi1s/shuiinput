import Foundation

public protocol InputEngineProtocol: AnyObject {
    var activeSchemaID: String? { get }
    var isReady: Bool { get }

    func startIfNeeded()
    func selectSchema(_ schemaID: String) -> Bool
    @discardableResult
    func warmUpSchema(_ schemaID: String) -> Bool
    func setOption(_ option: String, value: Bool)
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
    func setOption(_ option: String, value: Bool) {}
    func flushUserDictionaryIfNeeded() {}

    @discardableResult
    func warmUpSchema(_ schemaID: String) -> Bool {
        selectSchema(schemaID)
    }
}

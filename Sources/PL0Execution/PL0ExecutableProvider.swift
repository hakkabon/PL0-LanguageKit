import IncrementalParsing
import PL0Language
import LanguageTooling

/// Hosts that link execution opt into its advertised capabilities explicitly.
/// The editing provider and stdio server remain usable without a compiler.
public struct PL0ExecutableProvider: LanguageToolingProvider {
    private let editing = PL0Provider()
    public init() {}
    public var descriptor: LanguageProviderDescriptor {
        let base = editing.descriptor
        return .init(id: base.id, displayName: base.displayName,
            fileExtensions: base.fileExtensions, distribution: base.distribution,
            capabilities: base.capabilities.union([.compilation, .execution]))
    }
    public func makeToolingSession() -> any LanguageToolingSession { editing.makeToolingSession() }
    public func makeToolingSession(documentURI: String) -> any LanguageToolingSession {
        editing.makeToolingSession(documentURI: documentURI)
    }
}

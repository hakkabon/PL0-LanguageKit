import IncrementalParsing
import PL0Language

/// Independent command oracle for provider comparisons. Production has no
/// dependency on this backend; it never supplies fallback syntax or bindings.
package func makeReferenceProviderSession(documentURI: String = "language-document://pl0") -> PL0ProviderSession {
    PL0ProviderSession(backend: ReferenceProviderBackend(), documentURI: documentURI)
}

private actor ReferenceProviderBackend: PL0ProviderBackend {
    private let frontend = PL0ReferenceFrontend()
    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) -> PL0ProviderOutcome {
        let prepared = frontend.prepare(snapshot)
        let parse = frontend.parse(prepared)
        return .complete(PL0Analysis(prepared: prepared, parse: parse,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parse)))
    }
    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        try PL0Formatter().format(validated: frontend.parse(snapshot))
    }
    func reset() {}
}

import PL0Language

/// Comparison state is opt-in. Keep this session to retain native RNGLR reuse;
/// it shares the editor's prepared input rather than tokenizing independently.
public actor PL0ExperimentSession {
    private let editing: PL0LanguageSession
    private let ecosystem: PL0EcosystemParserSession
    public init(editing: PL0LanguageSession, languageKit: PL0LanguageKit = .bundled) {
        self.editing = editing
        ecosystem = PL0EcosystemParserSession(languageKit: languageKit)
    }
    public func compare(_ snapshot: SourceSnapshot) async throws -> EcosystemParserComparison {
        try await ecosystem.compare(editing.prepared(for: snapshot))
    }
}

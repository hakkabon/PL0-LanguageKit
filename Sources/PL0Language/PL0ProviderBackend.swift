import IncrementalParsing

/// Package-only seam for independent provider comparisons and deterministic
/// actor-reentrancy tests. Every backend returns the same authoritative analysis;
/// availability, source and work evidence are not repackaged in another result.
package protocol PL0ProviderBackend: Actor {
    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) async throws -> PL0Analysis
    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) async throws -> String
    func reset() async
}

extension PL0LanguageSession: PL0ProviderBackend {
    package func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                                change: IncrementalParsing.SourceChange?) -> PL0Analysis {
        analyze(snapshot, change: change)
    }
    package func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        try format(snapshot)
    }
}

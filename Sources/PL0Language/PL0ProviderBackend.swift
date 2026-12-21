import IncrementalParsing

/// Package-only seam for the adoption experiment. The production provider and
/// candidate share command/token projections, without making PL0Language depend
/// on PL0Experiments or advertising another public engine before adoption.
package protocol PL0ProviderBackend: Actor {
    func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                         change: IncrementalParsing.SourceChange?) async throws -> PL0ProviderOutcome
    func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) async throws -> String
    func reset() async
}

package enum PL0ProviderAnalysisState: Sendable {
    /// A complete derivation, possibly repaired. Diagnostics still block compilation.
    case complete, partial, diagnosticsOnly
}

/// Absence of semantic analysis is an explicit current-revision result, never
/// permission to keep the preceding revision's bindings or guess a repair.
package enum PL0ProviderOutcome: Sendable {
    case complete(PL0Analysis)
    case partial(PL0Analysis)
    case diagnosticsOnly(PL0PreparedFrontend, [ParseDiagnostic], parsingEvidence: IncrementalExecutionEvidence?)

    var analysis: PL0Analysis? {
        switch self {
        case .complete(let analysis), .partial(let analysis): analysis
        case .diagnosticsOnly: nil
        }
    }
    var prepared: PL0PreparedFrontend {
        switch self {
        case .complete(let analysis), .partial(let analysis): analysis.prepared
        case .diagnosticsOnly(let prepared, _, _): prepared
        }
    }
    var diagnostics: [ParseDiagnostic] {
        switch self {
        case .complete(let analysis), .partial(let analysis): analysis.parse.diagnostics
        case .diagnosticsOnly(_, let diagnostics, _): diagnostics
        }
    }
    var parsingEvidence: IncrementalExecutionEvidence? {
        guard case .diagnosticsOnly(_, _, let evidence) = self else { return nil }
        return evidence
    }
    var state: PL0ProviderAnalysisState {
        switch self {
        case .complete: .complete
        case .partial: .partial
        case .diagnosticsOnly: .diagnosticsOnly
        }
    }
}

extension PL0LanguageSession: PL0ProviderBackend {
    package func providerAnalyze(_ snapshot: IncrementalParsing.SourceSnapshot,
                                change: IncrementalParsing.SourceChange?) -> PL0ProviderOutcome {
        let value = analyze(snapshot, change: change)
        switch value.parse.syntaxAvailability {
        case .complete: return .complete(value)
        case .partial: return .partial(value)
        case .diagnosticsOnly:
            return .diagnosticsOnly(value.prepared, value.parse.diagnostics,
                parsingEvidence: value.prepared.lexed.diagnostics.isEmpty
                    ? value.parse.metrics.incrementalParsing.incrementalEvidence(
                        totalTokenCount: max(0, value.parse.tokens.count - 1)) : nil)
        }
    }
    package func providerFormat(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> String {
        try format(snapshot)
    }
}

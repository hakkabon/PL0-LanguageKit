import IncrementalParsing
import LanguageTooling

/// Consumer-neutral provider exported by the language kit. ModEdit,
/// Grammar-REPL, and other hosts can add presentation without wrapping the
/// PL/0 parser state in an application-owned protocol.
public struct PL0Provider: LanguageToolingProvider {
    public let descriptor = LanguageProviderDescriptor(
        id: "pl0",
        displayName: "PL/0",
        fileExtensions: ["pl0"],
        distribution: .externalLanguageKit,
        capabilities: [
            .syntaxHighlighting, .incrementalAnalysis, .diagnostics, .recovery,
            .formatting, .semantics,
        ])

    public init() {}

    public func makeToolingSession() -> any LanguageToolingSession {
        PL0ProviderSession()
    }

    public func makeToolingSession(
        documentURI: String
    ) -> any LanguageToolingSession {
        PL0ProviderSession(documentURI: documentURI)
    }
    /// Compatibility for older terminal-only repairs. Current providers publish
    /// concrete replacements from the active kit; editor/LSP consumers pass those
    /// through unchanged. Categories never acquire invented source spellings.
    public static func recoveryReplacement(for action: LanguageProviderRecoveryAction) -> String? {
        switch action {
        case .insert(let terminal, _):
            guard let kind = PL0TokenKind.allCases.first(where: { $0.displayName == terminal }),
                  let spelling = PL0LanguageKit.bundled.artifact.recoverySpellings[kind.grammarName]
            else { return nil }
            // This context-free host hook cannot inspect neighboring source.
            // Separate word literals conservatively so inserting END/THEN/DO
            // beside an identifier or number never merges authored tokens.
            return spelling.allSatisfy { $0.isLetter } ? " \(spelling) " : spelling
        case .delete: return ""
        case .replace(_, _, let replacement): return replacement
        default: return nil
        }
    }

}

public actor PL0ProviderSession: LanguageToolingSession {
    private let session: any PL0ProviderBackend
    private let artifactIdentity: IncrementalArtifactIdentity
    private let languageKit: PL0LanguageKit
    private let keywordSpellings: [String]
    private let documentURI: String
    private let beforeRenamePublication: (@Sendable () async -> Void)?
    private var generation = 0
    private var current: (analysis: PL0Analysis, tokens: [LanguageProviderToken])?
    package var analysisState: PL0SyntaxAvailability? {
        current?.analysis.parse.syntaxAvailability
    }

    public init(engine: ParserEngine = .grammarLL,
                languageKit: PL0LanguageKit = .bundled,
                documentURI: String = "language-document://pl0") {
        self.init(backend: PL0LanguageSession(engine: engine, languageKit: languageKit),
                  languageKit: languageKit, documentURI: documentURI)
    }

    package init(backend: any PL0ProviderBackend,
                 languageKit: PL0LanguageKit = .bundled,
                 documentURI: String = "language-document://pl0",
                 beforeRenamePublication: (@Sendable () async -> Void)? = nil) {
        self.languageKit = languageKit
        session = backend
        self.beforeRenamePublication = beforeRenamePublication
        artifactIdentity = languageKit.artifact.incrementalIdentity
        keywordSpellings = languageKit.keywordSpellings
        self.documentURI = documentURI
    }

    public func analyze(
        _ snapshot: IncrementalParsing.SourceSnapshot,
        change: IncrementalParsing.SourceChange?
    ) async throws -> LanguageProviderAnalysis {
        if let change, !change.after.isByteExactMatch(to: snapshot) {
            throw LanguageProviderError.inconsistentChange
        }
        // Clear first: a failed analysis must not leave commands bound to an
        // older document. Actors can reenter at await, so protect installations
        // with a generation ticket rather than letting a slow old result win.
        generation += 1
        let ticket = generation
        current = nil
        let analysis = try await session.providerAnalyze(snapshot, change: change)
        guard ticket == generation else { throw CancellationError() }
        // All source-dependent fields now come from this value. Reject a
        // backend result for another snapshot before installing any commands.
        guard analysis.prepared.sourceSnapshot.isByteExactMatch(to: snapshot) else {
            throw LanguageProviderError.inconsistentChange
        }
        let prepared = analysis.prepared
        let parse = analysis.parse
        // A diagnostics-only envelope retains source for highlighting, but its
        // presence never authorizes semantic commands or unvalidated repairs.
        let hasSemantics = parse.syntaxAvailability != .diagnosticsOnly
        let tokens = providerTokens(analysis)
        current = (analysis, tokens)
        var diagnostics = parse.diagnostics.map { diagnostic in
            LanguageProviderDiagnostic(
                id: diagnostic.id,
                severity: diagnostic.severity,
                message: diagnostic.message,
                range: diagnostic.range,
                expected: diagnostic.expected.map(\.rawValue))
        }
        diagnostics.append(contentsOf: (hasSemantics ? analysis.semantics.diagnostics : []).map {
            LanguageProviderDiagnostic(
                severity: .error,
                message: $0.message,
                range: $0.range)
        })
        var operations: [LanguageProviderOperationEvidence] = [
            .init(operation: "lexing", evidence: prepared.lexMetrics.incrementalEvidence)
        ]
        // No semantic pass ran for diagnostics-only outcomes. Lexical failure
        // bypasses recognition too; do not label work that never happened "full".
        if hasSemantics || prepared.lexed.diagnostics.isEmpty {
            // Diagnostics-only output reports canonical LL work, not the
            // supplementary inspector artifact, preserving the existing units.
            let evidence = hasSemantics ? Self.parserEvidence(parse)
                : parse.metrics.incrementalParsing.incrementalEvidence(
                    totalTokenCount: max(0, parse.tokens.count - 1))
            operations.append(.init(operation: "parsing", evidence: evidence))
        }
        if hasSemantics {
            operations.append(.init(operation: "semantics",
                evidence: analysis.semantics.reuseMetrics.incrementalEvidence))
        }
        return LanguageProviderAnalysis(
            languageID: "pl0",
            revision: snapshot.revision,
            artifact: artifactIdentity,
            tokens: tokens,
            diagnostics: diagnostics,
            recoveryEdits: hasSemantics ? PL0RecoveryProjection.providerEdits(
                parse.recovery.events, source: prepared.sourceSnapshot.text,
                languageKit: languageKit) : [],
            operations: operations)
    }

    public func completions(
        at position: ToolingPosition
    ) async throws -> [ToolingCompletionItem] {
        let (_, analysis, offset) = try toolingContext(at: position)
        let keywords = keywordSpellings.map {
            OrdinaryCompletions.keyword($0, detail: "PL/0 keyword")
        }
        let symbols = analysis.semantics.toolingIndex.visibleSymbols(at: offset)
        return OrdinaryCompletions.finalize(keywords + symbols.map(OrdinaryCompletions.symbol))
    }

    public func definition(at position: ToolingPosition) async throws -> ToolingLocation? {
        try documentQueries().definition(at: position)
    }

    public func hover(at position: ToolingPosition) async throws -> ToolingHover? {
        try documentQueries().hover(at: position, preferReferenceRange: true)
    }

    public func references(at position: ToolingPosition) async throws -> [ToolingLocation] {
        try await references(at: position, includeDeclaration: true)
    }

    public func references(at position: ToolingPosition, includeDeclaration: Bool) async throws -> [ToolingLocation] {
        try documentQueries().references(at: position, includeDeclaration: includeDeclaration)
    }

    private func documentQueries() throws -> DocumentSemanticQueries {
        guard let analysis = current?.analysis,
              analysis.parse.syntaxAvailability != .diagnosticsOnly else {
            throw LanguageToolingError.documentNotAnalyzed
        }
        let source = analysis.prepared.sourceSnapshot.text
        return DocumentSemanticQueries(index: analysis.semantics.toolingIndex,
                                       source: source, uri: documentURI)
    }

    public func prepareRename(at position: ToolingPosition) async throws -> ToolingRenameTarget? {
        let (text, analysis, offset) = try toolingContext(at: position)
        let index = analysis.semantics.toolingIndex
        guard let symbol = index.symbol(at: offset) else { return nil }
        let range = index.references(to: symbol.id).first {
            offset >= $0.location && offset <= $0.upperBound
        } ?? symbol.declarationRange
        return .init(range: SourceLineMap(text).toolingRange(range), placeholder: symbol.name)
    }

    public func rename(at position: ToolingPosition, to newName: String) async throws -> [ToolingTextEdit] {
        let (_, analysis, offset) = try toolingContext(at: position)
        let ticket = generation
        let edits = try await PL0SemanticRename.edits(analysis: analysis, offset: offset,
                                                      newName: newName, languageKit: languageKit)
        if let beforeRenamePublication { await beforeRenamePublication() }
        guard ticket == generation else { throw CancellationError() }
        return edits
    }

    public func semanticTokens() async throws -> ToolingSemanticTokensResult {
        guard let current else {
            throw LanguageToolingError.documentNotAnalyzed
        }
        let analysis = current.analysis
        let prepared = analysis.prepared
        let text = prepared.sourceSnapshot.text
        // Provider classification names are a public compatibility surface.
        // Normalize only their three symbol aliases for the standard LSP legend;
        // classification and declaration modifiers come from the common projection.
        let aliases = ["symbol.constant": "constant", "symbol.variable": "variable",
                       "symbol.procedure": "function"]
        let tokens = current.tokens.map { token in
            LanguageProviderToken(range: token.range,
                classification: aliases[token.classification] ?? token.classification,
                modifiers: token.modifiers)
        }
        return SemanticTokenEncoder.encode(
            tokens, source: text,
            resultID: "pl0:\(prepared.sourceSnapshot.revision.rawValue):"
                + prepared.grammarFingerprint)
    }

    /// Project authored lexical elements once by the same rules for both consumer
    /// APIs. Semantic facts supply existing classifications and declaration flags;
    /// lossless trivia adds comments, including unfinished block comments. Neither
    /// whitespace nor synthetic recovery terminals become highlighting tokens.
    private func providerTokens(_ analysis: PL0Analysis) -> [LanguageProviderToken] {
        // Both provider and LSP highlighting obey the same availability flag,
        // even if an unavailable analysis happens to carry older semantic facts.
        let tokens = analysis.parse.syntaxAvailability == .diagnosticsOnly
            ? [] : analysis.semantics.bindingHighlights
        let semantics = Dictionary(tokens.map { ($0.range, $0) },
                                   uniquingKeysWith: { first, _ in first })
        return analysis.prepared.lexed.losslessTokens.compactMap { element in
            if let token = semantics[element.range] {
                return LanguageProviderToken(
                    range: element.range,
                    classification: Self.classification(token.classification),
                    modifiers: token.isDeclaration ? ["declaration"] : [])
            }
            if case .token(let kind) = element.kind,
               let classification = kind.lexicalSemanticClassification {
                return LanguageProviderToken(range: element.range,
                    classification: Self.classification(classification))
            }
            guard case .trivia(let kind) = element.kind, kind != .whitespace else { return nil }
            return LanguageProviderToken(range: element.range, classification: "comment")
        }
    }

    public func format(_ snapshot: IncrementalParsing.SourceSnapshot) async throws
        -> String {
        try await session.providerFormat(snapshot)
    }

    /// Document-close/reset hook for the package-only adoption harness.
    package func reset() async {
        generation += 1
        current = nil
        await session.reset()
    }

    private static func parserEvidence(_ parse: ParseResult)
        -> IncrementalExecutionEvidence {
        switch parse.algorithmArtifact {
        case .lr(let artifact): artifact.incrementalEvidence
        case .earley(let artifact): artifact.incrementalEvidence
        case nil:
            parse.metrics.incrementalParsing.incrementalEvidence(
                totalTokenCount: max(0, parse.tokens.count - 1))
        }
    }

    private func toolingContext(
        at position: ToolingPosition
    ) throws -> (String, PL0Analysis, Int) {
        guard let analysis = current?.analysis,
              analysis.parse.syntaxAvailability != .diagnosticsOnly else {
            throw LanguageToolingError.documentNotAnalyzed
        }
        let text = analysis.prepared.sourceSnapshot.text
        guard let offset = SourceLineMap(text).offset(of: position) else {
            throw LanguageToolingError.invalidPosition(position)
        }
        return (text, analysis, offset)
    }

    private static func classification(_ value: PL0SemanticClassification) -> String {
        switch value {
        case .keyword: "keyword"
        case .number: "number"
        case .operatorToken: "operator"
        case .symbol(let kind): "symbol.\(kind.rawValue)"
        }
    }
}

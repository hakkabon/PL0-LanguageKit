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
    /// Shared with editor quick fixes. Categories such as identifier/number are
    /// never inserted as if they were literal source spellings.
    public static func recoveryReplacement(for action: LanguageProviderRecoveryAction) -> String? {
        switch action {
        case .insert(let terminal, _):
            guard let kind = PL0TokenKind.allCases.first(where: { $0.displayName == terminal }),
                  let rule = PL0LanguageKit.bundled.artifact.lexicalSpecification.significantRules.first(where: { $0.name == kind.grammarName }),
                  case .literal(let spelling) = rule.matcher else { return nil }
            // This context-free host hook cannot inspect neighboring source.
            // Separate word literals conservatively so inserting END/THEN/DO
            // beside an identifier or number never merges authored tokens.
            return spelling.allSatisfy { $0.isLetter } ? " \(spelling) " : spelling
        case .delete: return ""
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
    private var generation = 0
    private var currentAnalysis: PL0Analysis?
    package var analysisState: PL0SyntaxAvailability? {
        currentAnalysis?.parse.syntaxAvailability
    }

    public init(engine: ParserEngine = .grammarLL,
                languageKit: PL0LanguageKit = .bundled,
                documentURI: String = "language-document://pl0") {
        self.init(backend: PL0LanguageSession(engine: engine, languageKit: languageKit),
                  languageKit: languageKit, documentURI: documentURI)
    }

    package init(backend: any PL0ProviderBackend,
                 languageKit: PL0LanguageKit = .bundled,
                 documentURI: String = "language-document://pl0") {
        self.languageKit = languageKit
        session = backend
        artifactIdentity = languageKit.artifact.incrementalIdentity
        keywordSpellings = languageKit.keywordSpellings
        self.documentURI = documentURI
    }

    public func analyze(
        _ snapshot: IncrementalParsing.SourceSnapshot,
        change: IncrementalParsing.SourceChange?
    ) async throws -> LanguageProviderAnalysis {
        if let change, change.after != snapshot {
            throw LanguageProviderError.inconsistentChange
        }
        // Clear first: a failed analysis must not leave commands bound to an
        // older document. Actors can reenter at await, so protect installations
        // with a generation ticket rather than letting a slow old result win.
        generation += 1
        let ticket = generation
        currentAnalysis = nil
        let analysis = try await session.providerAnalyze(snapshot, change: change)
        guard ticket == generation else { throw CancellationError() }
        // All source-dependent fields now come from this value. Reject a
        // backend result for another snapshot before installing any commands.
        guard analysis.prepared.sourceSnapshot == snapshot else {
            throw LanguageProviderError.inconsistentChange
        }
        currentAnalysis = analysis
        let prepared = analysis.prepared
        let parse = analysis.parse
        // A diagnostics-only envelope retains source for highlighting, but its
        // presence never authorizes semantic commands or unvalidated repairs.
        let hasSemantics = parse.syntaxAvailability != .diagnosticsOnly
        let tokens = providerTokens(analysis)
        var diagnostics = parse.diagnostics.map { diagnostic in
            LanguageProviderDiagnostic(
                id: diagnostic.id,
                severity: Self.severity(diagnostic.severity),
                message: diagnostic.message,
                range: diagnostic.range.incrementalRange,
                expected: diagnostic.expected.map(\.rawValue))
        }
        diagnostics.append(contentsOf: (hasSemantics ? analysis.semantics.diagnostics : []).map {
            LanguageProviderDiagnostic(
                severity: .error,
                message: $0.message,
                range: $0.range.incrementalRange)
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
            recoveryEdits: (hasSemantics ? parse.recovery.events : []).map { event in
                let action: LanguageProviderRecoveryAction
                switch event.action {
                case .insert(let kind, let offset):
                    action = .insert(
                        terminal: kind.displayName, atUTF16Offset: offset)
                case .delete(let token):
                    action = .delete(
                        terminal: token.kind.displayName, range: token.range)
                }
                return LanguageProviderRecoveryEdit(
                    action: action,
                    expected: event.expected.map(\.displayName),
                    cost: event.cost,
                    diagnosticID: event.diagnosticIDs.first)
            },
            operations: operations)
    }

    public func completions(
        at position: ToolingPosition
    ) async throws -> [ToolingCompletionItem] {
        let (_, analysis, offset) = try toolingContext(at: position)
        let keywords = keywordSpellings.map {
            ToolingCompletionItem(
                label: $0,
                kind: .keyword,
                detail: "PL/0 keyword",
                insertText: $0)
        }
        let symbols = analysis.semantics.toolingIndex.visibleSymbols(at: offset).map {
            ToolingCompletionItem(
                label: $0.name,
                kind: Self.completionKind($0.kind),
                detail: $0.detail ?? $0.kind.rawValue,
                insertText: $0.name)
        }
        return (keywords + symbols).toolingUniquedByID().sorted {
            $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }

    public func definition(
        at position: ToolingPosition
    ) async throws -> ToolingLocation? {
        let (text, analysis, offset) = try toolingContext(at: position)
        guard let symbol = analysis.semantics.toolingIndex.symbol(at: offset) else {
            return nil
        }
        return ToolingLocation(
            uri: documentURI,
            range: SourceLineMap(text).toolingRange(symbol.declarationRange))
    }

    public func hover(at position: ToolingPosition) async throws -> ToolingHover? {
        let (text, analysis, offset) = try toolingContext(at: position)
        guard let symbol = analysis.semantics.toolingIndex.symbol(at: offset) else {
            return nil
        }
        return ToolingHover(
            contents: symbol.detail ?? "\(symbol.kind.rawValue) \(symbol.name)",
            range: SourceLineMap(text).toolingRange(
                analysis.semantics.toolingIndex.references(to: symbol.id).first {
                    offset >= $0.location && offset < $0.upperBound
                } ?? symbol.declarationRange))
    }

    public func references(
        at position: ToolingPosition
    ) async throws -> [ToolingLocation] {
        try await references(at: position, includeDeclaration: true)
    }

    public func references(at position: ToolingPosition, includeDeclaration: Bool) async throws -> [ToolingLocation] {
        let (text, analysis, offset) = try toolingContext(at: position)
        let index = analysis.semantics.toolingIndex
        guard let symbol = index.symbol(at: offset) else { return [] }
        let map = SourceLineMap(text)
        return index.references(to: symbol.id, includeDeclaration: includeDeclaration).map {
            ToolingLocation(uri: documentURI, range: map.toolingRange($0))
        }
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
        let (text, analysis, offset) = try toolingContext(at: position)
        return try await PL0SemanticRename.edits(source: text, analysis: analysis, offset: offset,
                                                 newName: newName, languageKit: languageKit)
    }

    public func semanticTokens() async throws -> ToolingSemanticTokensResult {
        guard let analysis = currentAnalysis else {
            throw LanguageToolingError.documentNotAnalyzed
        }
        let prepared = analysis.prepared
        let text = prepared.sourceSnapshot.text
        // Provider classification names are a public compatibility surface.
        // Normalize only their three symbol aliases for the standard LSP legend;
        // classification and declaration modifiers come from the common projection.
        let aliases = ["symbol.constant": "constant", "symbol.variable": "variable",
                       "symbol.procedure": "function"]
        let tokens = providerTokens(analysis).map { token in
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
            ? [] : analysis.semantics.semanticTokens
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
        currentAnalysis = nil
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
        guard let analysis = currentAnalysis,
              analysis.parse.syntaxAvailability != .diagnosticsOnly else {
            throw LanguageToolingError.documentNotAnalyzed
        }
        let text = analysis.prepared.sourceSnapshot.text
        guard let offset = SourceLineMap(text).offset(of: position) else {
            throw LanguageToolingError.invalidPosition(position)
        }
        return (text, analysis, offset)
    }

    private static func completionKind(
        _ kind: ToolingSymbolKind
    ) -> ToolingCompletionKind {
        if kind == .constant { return .constant }
        if kind == .function { return .function }
        return .variable
    }

    private static func classification(_ value: PL0SemanticClassification) -> String {
        switch value {
        case .keyword: "keyword"
        case .number: "number"
        case .operatorToken: "operator"
        case .symbol(let kind): "symbol.\(kind.rawValue)"
        }
    }

    private static func severity(_ value: PL0Language.DiagnosticSeverity)
        -> IncrementalParsing.DiagnosticSeverity {
        switch value {
        case .error: .error
        case .warning: .warning
        case .information: .information
        }
    }
}

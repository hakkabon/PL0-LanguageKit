import Foundation
import IncrementalParsing

/// The grammar LL runtime owns canonical editing syntax. LR and Earley choices
/// additionally expose their native artifacts without replacing recovery/bindings.
public enum ParserEngine: String, Sendable, CaseIterable, Hashable {
    case grammarLL = "Grammar LL"
    case generatedLR = "Generated SLR(1)"
    case earley = "Earley Chart"

    /// Compatibility spelling for existing hosts. Selects Grammar LL; the
    /// independent reference recognizer now belongs to PL0Experiments.
    public static var referenceLL: Self { .grammarLL }
}

/// Immutable output of the shared lexical front end. Editor analysis,
/// ecosystem comparisons, formatting, compilation and LSP features can pass
/// this value onward without rebuilding a token stream or losing its exact
/// source/revision relationship.
public struct PL0PreparedFrontend: Sendable {
    public let sourceSnapshot: IncrementalParsing.SourceSnapshot
    public let change: IncrementalParsing.SourceChange?
    private let legacyEditHint: SourceEdit?
    /// Compatibility view only; internal cache identity uses sourceSnapshot.
    public var snapshot: SourceSnapshot {
        .init(version: sourceSnapshot.revision.rawValue, text: sourceSnapshot.text, edit: legacyEditHint)
    }
    public let lexed: LexResult
    public let input: ParserInput
    public let grammarFingerprint: String
    public let lexingNanoseconds: UInt64
    public let lexMetrics: IncrementalLexMetrics

    package init(snapshot: SourceSnapshot, lexed: LexResult,
         languageKit: PL0LanguageKit,
         lexingNanoseconds: UInt64, lexMetrics: IncrementalLexMetrics) {
        self.init(sourceSnapshot: snapshot.canonical, change: nil, lexed: lexed,
            languageKit: languageKit, lexingNanoseconds: lexingNanoseconds,
            lexMetrics: lexMetrics, legacyEditHint: snapshot.edit)
    }
    package init(sourceSnapshot: IncrementalParsing.SourceSnapshot, change: IncrementalParsing.SourceChange?,
         lexed: LexResult, languageKit: PL0LanguageKit,
         lexingNanoseconds: UInt64, lexMetrics: IncrementalLexMetrics,
         legacyEditHint: SourceEdit? = nil) {
        self.sourceSnapshot = sourceSnapshot
        self.change = change
        self.legacyEditHint = legacyEditHint ?? change.map(SourceSnapshot.init)?.edit
        self.lexed = lexed
        self.input = ParserInput(tokens: lexed.tokens, lexicalDiagnostics: lexed.diagnostics, source: sourceSnapshot.text)
        self.grammarFingerprint = languageKit.artifact.fingerprint
        self.lexingNanoseconds = lexingNanoseconds
        self.lexMetrics = lexMetrics
    }

}

public struct PL0Frontend: Sendable {
    public let engine: ParserEngine
    public let languageKit: PL0LanguageKit

    public init(engine: ParserEngine = .grammarLL,
                languageKit: PL0LanguageKit = .bundled) {
        self.engine = engine
        self.languageKit = languageKit
    }

    public func prepare(_ snapshot: SourceSnapshot) -> PL0PreparedFrontend {
        let prepared = prepare(snapshot.canonical)
        return PL0PreparedFrontend(snapshot: snapshot, lexed: prepared.lexed,
            languageKit: languageKit, lexingNanoseconds: prepared.lexingNanoseconds,
            lexMetrics: prepared.lexMetrics)
    }

    public func prepare(_ snapshot: IncrementalParsing.SourceSnapshot) -> PL0PreparedFrontend {
        let clock = ContinuousClock()
        let start = clock.now
        let lexed = PL0Lexer(languageKit: languageKit).tokenize(snapshot)
        return PL0PreparedFrontend(sourceSnapshot: snapshot, change: nil, lexed: lexed,
            languageKit: languageKit, lexingNanoseconds: Self.nanoseconds(start.duration(to: clock.now)),
            lexMetrics: IncrementalLexMetrics(scannedUTF16Length: snapshot.utf16Count,
                generatedTokenCount: lexed.tokens.count, reusedPrefixTokenCount: 0,
                reusedSuffixTokenCount: 0, converged: false, incremental: false))
    }

    public func parse(_ snapshot: IncrementalParsing.SourceSnapshot) -> ParseResult {
        parse(prepare(snapshot))
    }

    public func parse(_ snapshot: SourceSnapshot) -> ParseResult {
        parse(prepare(snapshot))
    }

    public func parse(_ prepared: PL0PreparedFrontend) -> ParseResult {
        analyze(prepared).parse
    }

    /// Execute once and return the complete result, including its existing
    /// semantic index. Parsing APIs are projections of this same execution.
    public func analyze(_ prepared: PL0PreparedFrontend) -> PL0Analysis {
        var state = PL0ParserState(engine: engine, languageKit: languageKit)
        return analyze(prepared, state: &state)
    }

    func analyze(_ prepared: PL0PreparedFrontend, state: inout PL0ParserState) -> PL0Analysis {
        precondition(prepared.grammarFingerprint == languageKit.artifact.fingerprint
            && state.engine == engine && state.languageKit.artifact.grammarIdentity == languageKit.artifact.grammarIdentity,
            "Parser state and prepared input must belong to this frontend")
        return state.analyze(prepared)
    }

    private static func nanoseconds(_ duration: Duration) -> UInt64 {
        let parts = duration.components
        return UInt64(max(0, parts.seconds)) &* 1_000_000_000
            &+ UInt64(max(0, parts.attoseconds) / 1_000_000_000)
    }
}

/// Owns one document's native caches and completed analysis. A completed
/// operation can still contain syntax errors or diagnostics-only availability;
/// retaining its result never certifies acceptance or enables compilation.
public actor PL0LanguageSession {
    private var tokenizer: PL0IncrementalTokenizer
    private var parserState: PL0ParserState
    private let frontend: PL0Frontend
    public var languageKit: PL0LanguageKit { frontend.languageKit }
    private var completedAnalysis: PL0Analysis?
    // Preparation is useful before parsing (for example, engine comparisons).
    // Keep its one-entry cache independent of the completed document result.
    private var preparationCache: PL0PreparedFrontend?

    public init(engine: ParserEngine = .grammarLL,
                languageKit: PL0LanguageKit = .bundled) {
        tokenizer = PL0IncrementalTokenizer(languageKit: languageKit)
        parserState = PL0ParserState(engine: engine, languageKit: languageKit)
        frontend = PL0Frontend(engine: engine, languageKit: languageKit)
    }

    public func parse(_ snapshot: SourceSnapshot) -> ParseResult {
        analyze(snapshot).parse
    }

    public func parse(_ snapshot: IncrementalParsing.SourceSnapshot,
                      change: IncrementalParsing.SourceChange? = nil) -> ParseResult {
        analyze(snapshot, change: change).parse
    }

    public func analyze(_ snapshot: SourceSnapshot) -> PL0Analysis {
        analyze(snapshot.canonical, change: validatedChange(for: snapshot))
    }

    public func analyze(
        _ snapshot: IncrementalParsing.SourceSnapshot,
        change: IncrementalParsing.SourceChange? = nil
    ) -> PL0Analysis {
        precondition(change?.after.isByteExactMatch(to: snapshot) ?? true)
        if let completedAnalysis, completedAnalysis.prepared.sourceSnapshot.isByteExactMatch(to: snapshot) {
            return completedAnalysis
        }
        let validatedChange = change.flatMap { edit in
            completedAnalysis?.prepared.sourceSnapshot.isByteExactMatch(to: edit.before) == true
                ? edit : nil
        }
        let start = ContinuousClock.now
        let tokenized = tokenizer.tokenize(snapshot, change: validatedChange)
        let lexingNanoseconds = pl0ParsingNanoseconds(since: start)
        if !tokenized.metrics.incremental { parserState.reset() }
        let prepared = PL0PreparedFrontend(
            sourceSnapshot: snapshot, change: validatedChange, lexed: tokenized.lexed,
            languageKit: languageKit, lexingNanoseconds: lexingNanoseconds,
            lexMetrics: tokenized.metrics)
        let analysis = frontend.analyze(prepared, state: &parserState)
        completedAnalysis = analysis
        preparationCache = nil // The completed value now owns this lexical input.
        return analysis
    }

    /// Legacy hints contain no replacement text. Reconstruct a transition only
    /// when applying it to the completed source proves the entire new snapshot.
    /// Unrelated preparation must never change this edit-validation baseline.
    private func validatedChange(for snapshot: SourceSnapshot) -> IncrementalParsing.SourceChange? {
        guard let before = completedAnalysis?.prepared.sourceSnapshot, let hint = snapshot.edit,
              hint.baseVersion == nil || hint.baseVersion == before.revision.rawValue,
              hint.replacedRange.location >= 0, hint.replacedRange.length >= 0,
              hint.replacedRange.location <= before.utf16Count,
              hint.replacedRange.length <= before.utf16Count - hint.replacedRange.location,
              hint.replacedRange.location <= snapshot.text.utf16.count,
              hint.replacementLength <= snapshot.text.utf16.count - hint.replacedRange.location else { return nil }
        let replacementRange = IncrementalParsing.SourceRange(
            location: hint.replacedRange.location, length: hint.replacementLength)
        guard let bounds = replacementRange.stringRange(in: snapshot.text) else { return nil }
        let replacement = String(snapshot.text[bounds])
        let batch = IncrementalParsing.SourceEditBatch(baseRevision: before.revision,
            resultRevision: snapshot.canonical.revision,
            replacements: [.init(range: hint.replacedRange, replacement: replacement)])
        guard let change = try? batch.applying(to: before), change.after.isByteExactMatch(to: snapshot.canonical) else { return nil }
        return change
    }

    public func format(_ snapshot: SourceSnapshot,
                       indentationWidth: Int = 2) throws -> String {
        try format(snapshot.canonical, indentationWidth: indentationWidth)
    }

    public func format(_ snapshot: IncrementalParsing.SourceSnapshot,
                       indentationWidth: Int = 2) throws -> String {
        let formatter = PL0Formatter(indentationWidth: indentationWidth, frontend: frontend)
        if let completedAnalysis, completedAnalysis.prepared.sourceSnapshot.isByteExactMatch(to: snapshot) {
            // The writer still checks availability and syntax diagnostics. Reuse
            // the current result even when it must reject formatting; no second
            // parser/binder run is needed to establish the same error again.
            return try formatter.format(validated: completedAnalysis.parse)
        }
        // Formatting other text does not advance the document's native caches.
        return try formatter.format(prepared(for: snapshot))
    }

    public func reset() {
        tokenizer.reset()
        parserState.reset()
        completedAnalysis = nil
        preparationCache = nil
    }

    /// Shares lexical input without executing syntax or binding work. Looking up
    /// another snapshot cannot displace the last completed analysis.
    public func prepared(for snapshot: SourceSnapshot) -> PL0PreparedFrontend {
        prepared(for: snapshot.canonical)
    }

    public func prepared(for snapshot: IncrementalParsing.SourceSnapshot) -> PL0PreparedFrontend {
        if let completedAnalysis, completedAnalysis.prepared.sourceSnapshot.isByteExactMatch(to: snapshot) {
            return completedAnalysis.prepared
        }
        if let preparationCache, preparationCache.sourceSnapshot.isByteExactMatch(to: snapshot) { return preparationCache }
        let prepared = frontend.prepare(snapshot)
        preparationCache = prepared
        return prepared
    }
}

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
        precondition(prepared.grammarFingerprint == languageKit.artifact.fingerprint,
                     "Prepared PL/0 input belongs to a different grammar artifact")
        var state = PL0ParserState(engine: engine, languageKit: languageKit)
        return parse(prepared, state: &state)
    }

    func parse(_ prepared: PL0PreparedFrontend, state: inout PL0ParserState) -> ParseResult {
        precondition(prepared.grammarFingerprint == languageKit.artifact.fingerprint
            && state.engine == engine && state.languageKit.artifact.grammarIdentity == languageKit.artifact.grammarIdentity,
            "Parser state and prepared input must belong to this frontend")
        return state.parse(prepared)
    }

    /// Consume one canonical execution and its retained semantic index. Clients
    /// needing bindings should not run another analyzer over the same tree.
    public func analyze(_ prepared: PL0PreparedFrontend) -> PL0Analysis {
        var state = PL0ParserState(engine: engine, languageKit: languageKit)
        let parsed = parse(prepared, state: &state)
        return state.analysis ?? PL0Analysis(prepared: prepared, parse: parsed,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parsed))
    }

    private static func nanoseconds(_ duration: Duration) -> UInt64 {
        let parts = duration.components
        return UInt64(max(0, parts.seconds)) &* 1_000_000_000
            &+ UInt64(max(0, parts.attoseconds) / 1_000_000_000)
    }
}

/// Serializes incremental tokenizer state for one open document. The editor
/// may cancel an awaiting UI task without racing the token cache itself.
public actor PL0LanguageSession {
    private var tokenizer: PL0IncrementalTokenizer
    private var parserState: PL0ParserState
    private let frontend: PL0Frontend
    public var languageKit: PL0LanguageKit { frontend.languageKit }
    private var lastPrepared: PL0PreparedFrontend?
    private var lastParse: ParseResult?
    private var lastParseSnapshot: IncrementalParsing.SourceSnapshot?
    private var lastAnalysis: PL0Analysis?

    public init(engine: ParserEngine = .grammarLL,
                languageKit: PL0LanguageKit = .bundled) {
        tokenizer = PL0IncrementalTokenizer(languageKit: languageKit)
        parserState = PL0ParserState(engine: engine, languageKit: languageKit)
        frontend = PL0Frontend(engine: engine, languageKit: languageKit)
    }

    public func parse(_ snapshot: SourceSnapshot) -> ParseResult {
        parse(snapshot.canonical, change: validatedChange(for: snapshot))
    }

    /// Legacy hints contain no replacement text. Reconstruct a transition only
    /// when applying it to the retained source proves the complete new snapshot.
    /// Stale, inconsistent or surrogate-splitting hints safely become full scans.
    private func validatedChange(for snapshot: SourceSnapshot) -> IncrementalParsing.SourceChange? {
        guard let before = lastParseSnapshot, let hint = snapshot.edit,
              hint.baseVersion == nil || hint.baseVersion == before.revision.rawValue,
              hint.replacedRange.location >= 0, hint.replacedRange.length >= 0,
              hint.replacedRange.location <= before.utf16Count,
              hint.replacedRange.length <= before.utf16Count - hint.replacedRange.location,
              hint.replacedRange.location <= snapshot.text.utf16.count,
              hint.replacementLength <= snapshot.text.utf16.count - hint.replacedRange.location else { return nil }
        let replacement = (snapshot.text as NSString).substring(with: NSRange(
            location: hint.replacedRange.location, length: hint.replacementLength))
        let batch = IncrementalParsing.SourceEditBatch(baseRevision: before.revision,
            resultRevision: snapshot.canonical.revision,
            replacements: [.init(range: hint.replacedRange, replacement: replacement)])
        guard let change = try? batch.applying(to: before), change.after == snapshot.canonical else { return nil }
        return change
    }

    public func parse(_ snapshot: IncrementalParsing.SourceSnapshot,
                      change: IncrementalParsing.SourceChange? = nil) -> ParseResult {
        precondition(change == nil || change?.after == snapshot)
        if lastParseSnapshot == snapshot, lastPrepared?.sourceSnapshot == snapshot, let lastParse { return lastParse }
        let clock = ContinuousClock()
        let start = clock.now
        let tokenized = tokenizer.tokenize(snapshot, change: change)
        return accept(tokenized, snapshot: snapshot, change: change, startedAt: start, clock: clock)
    }

    private func accept(
        _ tokenized: IncrementalLexResult,
        snapshot: IncrementalParsing.SourceSnapshot,
        change: IncrementalParsing.SourceChange?,
        startedAt start: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> ParseResult {
        let duration = start.duration(to: clock.now)
        let parts = duration.components
        let nanoseconds = UInt64(max(0, parts.seconds)) &* 1_000_000_000
            &+ UInt64(max(0, parts.attoseconds) / 1_000_000_000)
        if !tokenized.metrics.incremental {
            parserState.reset()
        }
        let prepared = PL0PreparedFrontend(
            sourceSnapshot: snapshot, change: change, lexed: tokenized.lexed,
            languageKit: frontend.languageKit,
            lexingNanoseconds: nanoseconds, lexMetrics: tokenized.metrics)
        lastPrepared = prepared
        let result = frontend.parse(prepared, state: &parserState)
        lastParse = result
        lastParseSnapshot = snapshot
        lastAnalysis = parserState.analysis ?? PL0Analysis(prepared: prepared, parse: result,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: result))
        return result
    }

    public func format(_ snapshot: SourceSnapshot,
                       indentationWidth: Int = 2) throws -> String {
        try format(snapshot.canonical, indentationWidth: indentationWidth)
    }

    public func format(_ snapshot: IncrementalParsing.SourceSnapshot,
                       indentationWidth: Int = 2) throws -> String {
        try PL0Formatter(indentationWidth: indentationWidth, frontend: frontend)
            .format(prepared(for: snapshot))
    }

    public func analyze(_ snapshot: SourceSnapshot) -> PL0Analysis {
        _ = parse(snapshot)
        return analysis(for: snapshot.canonical)
    }

    public func analyze(
        _ snapshot: IncrementalParsing.SourceSnapshot,
        change: IncrementalParsing.SourceChange? = nil
    ) -> PL0Analysis {
        _ = parse(snapshot, change: change)
        return analysis(for: snapshot)
    }

    public func reset() {
        tokenizer.reset()
        parserState.reset()
        lastPrepared = nil
        lastParse = nil
        lastParseSnapshot = nil
        lastAnalysis = nil
    }

    /// Shares the retained lexical input with optional experiment clients.
    public func prepared(for snapshot: SourceSnapshot) -> PL0PreparedFrontend {
        prepared(for: snapshot.canonical)
    }

    public func prepared(for snapshot: IncrementalParsing.SourceSnapshot) -> PL0PreparedFrontend {
        if let lastPrepared, lastPrepared.sourceSnapshot == snapshot { return lastPrepared }
        let prepared = frontend.prepare(snapshot)
        lastPrepared = prepared
        return prepared
    }

    private func analysis(for snapshot: IncrementalParsing.SourceSnapshot) -> PL0Analysis {
        if let lastAnalysis, lastAnalysis.prepared.sourceSnapshot == snapshot {
            return lastAnalysis
        }
        let parsed: ParseResult
        if let lastParse, lastParseSnapshot == snapshot,
           lastPrepared?.sourceSnapshot == snapshot {
            parsed = lastParse
        } else {
            parsed = parse(snapshot)
        }
        let prepared = prepared(for: snapshot)
        let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: parsed)
        let analysis = PL0Analysis(prepared: prepared, parse: parsed,
                                   semantics: semantics)
        lastAnalysis = analysis
        return analysis
    }
}

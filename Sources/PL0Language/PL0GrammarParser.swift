import Foundation
import Grammar
import LL_Parsing
import Parser

public enum PL0GrammarParserError: Error, Equatable, CustomStringConvertible {
    case lexicalFailure
    case recognitionRejected(String)
    case unsupportedProjection(rule: String, children: [String])
    case sourceLeafMismatch(Int)
    case unsupportedTerminal(String)

    public var description: String {
        switch self {
        case .lexicalFailure: "The grammar parser requires lexically valid input."
        case .recognitionRejected(let detail): "Native LL recognition rejected input: \(detail)"
        case .unsupportedProjection(let rule, let children):
            "Unsupported CST projection for \(rule): \(children.joined(separator: ", "))"
        case .sourceLeafMismatch(let index): "Native tree leaf does not match source token \(index)."
        case .unsupportedTerminal(let terminal): "No typed PL/0 terminal for \(terminal)."
        }
    }
}

/// Canonical grammar-driven editing parser. `parse` requires
/// valid input; `parseRecovering` projects only a strictly validated repair.
/// Both assign the same semantic CST roles to a grammar-owned derivation, with
/// no reference-parser fallback. Stateless calls claim no native reuse; the
/// session overload reports actual accepted-rule work avoided.
/// Instances retain grammar configuration and should be used synchronously.
public struct PL0GrammarParser {
    public let languageKit: PL0LanguageKit
    private let parser: LLParser

    public init(languageKit: PL0LanguageKit = .bundled) {
        self.languageKit = languageKit
        // The lowered grammar names token classes like literal terminals.
        // Preserve the lexical distinction: EOF may synthesize finite grammar
        // spellings, never an identifier or number with invented source identity.
        let finite = languageKit.artifact.lexicalSpecification.significantRules.compactMap { rule -> Terminal? in
            guard case .literal = rule.matcher else { return nil }
            return Terminal(string: rule.name)
        }
        parser = LLParser(grammar: pl0EcosystemGrammar(languageKit.artifact),
                          eofCompletionTerminals: Set(finite), continuationInsertionTerminals: Set(finite),
                          continuationHoleNonterminals: [.init(name: "Relation")],
                          requiredSuffixBoundaries: [Terminal(string: "THEN"), Terminal(string: "DO")])
    }

    public func parse(_ prepared: PL0PreparedFrontend) throws -> PL0ParseResult {
        try languageKit.artifact.requireFingerprint(prepared.grammarFingerprint)
        guard prepared.lexed.diagnostics.isEmpty else { throw PL0GrammarParserError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let native: ParseTree
        do { native = try parser.parse(stream: stream) }
        catch { throw PL0GrammarParserError.recognitionRejected(String(describing: error)) }
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
                                                    endOfInputOffset: stream.source.utf16.count)
        var source = PL0SourceMapping(tokens: stream.tokens, kinds: stream.tokens.map(\.kind),
                                        source: stream.source, sourceMap: sourceMap)
        let derivation = try source.located(native)
        guard source.ordinal == stream.count else { throw PL0GrammarParserError.sourceLeafMismatch(source.ordinal) }
        let root = try PL0CSTProjection().project(derivation)
        let tree = ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens)
        let nanoseconds = pl0ParsingNanoseconds(since: start)
        return makeResult(prepared, tree: tree, nanoseconds: nanoseconds)
    }

    /// One result contract for strict and recovered derivations. No reuse is
    /// claimed merely because grammar configuration or lexical tokens survive.
    private func makeResult(_ prepared: PL0PreparedFrontend, tree: ConcreteSyntaxTree,
        diagnostics: [PL0Language.ParseDiagnostic] = [],
        recovery: RecoveryModel = .init(actions: [], expectations: [], diagnostics: []),
        nanoseconds: UInt64, recovering: Bool = false,
        nativeReuse: LLParserReuseMetrics? = nil,
        availability: PL0SyntaxAvailability = .complete) -> PL0ParseResult {
        var capabilities: LanguageParserCapabilities = [.deterministicTree]
        if recovering { capabilities.formUnion([.errorRecovery, .expectedTokens]) }
        if nativeReuse != nil { capabilities.insert(.incremental) }
        return PL0ParseResult(version: prepared.sourceSnapshot.revision.rawValue,
            parser: .init(id: "grammar-ll", displayName: "Grammar LL",
                          capabilities: capabilities),
            grammarArtifact: languageKit.artifact.grammarIdentity,
            tokens: prepared.lexed.tokens, losslessTokens: prepared.lexed.losslessTokens,
            syntaxTree: tree, diagnostics: diagnostics,
            recovery: recovery,
            metrics: .init(sourceLength: prepared.sourceSnapshot.utf16Count, tokenCount: prepared.lexed.tokens.filter { $0.kind != .endOfFile }.count,
                lexingNanoseconds: prepared.lexingNanoseconds, parsingNanoseconds: nanoseconds,
                recoveryCount: recovery.actions.count, incrementalLexing: prepared.lexMetrics,
                incrementalParsing: .init(reusedNodeCount: 0, reusedTokenCount: nativeReuse?.reusedTokens ?? 0,
                                          parsedNodeCount: tree.root.nodeCount,
                                          incremental: (nativeReuse?.reusedRules ?? 0) > 0)),
            syntaxAvailability: availability)
    }
}

/// Syntax-only output of recovery and source projection. Semantic binding is
/// coordinated by PL0GrammarSession, including the public trial adapters.
struct PL0GrammarRecoverySyntax {
    let recovery: LLParseResult
    let validatedTree: ParseTree?
    let sourceMap: ParseRecoverySourceMap
    let parse: PL0ParseResult?
    let partialParse: PL0ParseResult?
    let elapsedNanoseconds: UInt64
    let nativeReuse: LLParserReuseMetrics?
}

/// Compatibility evidence for recovery experiments. Complete syntax and proven
/// partial analysis remain separate; neither repairs nor holes authorize compile.
public struct PL0GrammarRecoveryResult {
    private let syntax: PL0GrammarRecoverySyntax
    public var recovery: LLParseResult { syntax.recovery }
    /// Present only when the whole repaired stream parses strictly.
    public var validatedTree: ParseTree? { syntax.validatedTree }
    public var sourceMap: ParseRecoverySourceMap { syntax.sourceMap }
    public var parse: PL0ParseResult? { syntax.parse }
    public let partialAnalysis: PL0Analysis?
    public var elapsedNanoseconds: UInt64 { syntax.elapsedNanoseconds }
    /// Nil for stateless runs. Recovered runs never seed the next native memo.
    public var nativeReuse: LLParserReuseMetrics? { syntax.nativeReuse }

    init(syntax: PL0GrammarRecoverySyntax, partialAnalysis: PL0Analysis?) {
        self.syntax = syntax
        self.partialAnalysis = partialAnalysis
    }
    public var complete: Bool { validatedTree != nil }
    public var repairCost: Int {
        recovery.recoveryEdits.reduce(0) { cost, edit in
            switch edit {
            case .insert, .delete: return cost + 1
            case .skip(let terminals, _): return cost + terminals.count
            }
        }
    }
}

public extension PL0GrammarParser {
    /// Recovery policy remains owned by LL-Parsing. No reference parser result
    /// or token-scanning fallback contributes to this candidate's result.
    func parseRecovering(_ prepared: PL0PreparedFrontend) throws -> PL0GrammarRecoveryResult {
        PL0GrammarSession.recoveryEvidence(try recoverySyntax(prepared), prepared: prepared)
    }

    internal func recoverySyntax(_ prepared: PL0PreparedFrontend) throws -> PL0GrammarRecoverySyntax {
        try languageKit.artifact.requireFingerprint(prepared.grammarFingerprint)
        guard prepared.lexed.diagnostics.isEmpty else { throw PL0GrammarParserError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let captured = parser.parseWithRecoverySyntax(stream: stream)
        return try projectRecovery(prepared, stream: stream, captured: captured, start: start)
    }

    /// Same recovery and CST projection with native accepted-rule memoization.
    func parseRecovering(_ prepared: PL0PreparedFrontend,
        session: inout LLParseSession) throws -> PL0GrammarRecoveryResult {
        PL0GrammarSession.recoveryEvidence(try recoverySyntax(prepared, session: &session), prepared: prepared)
    }

    internal func recoverySyntax(_ prepared: PL0PreparedFrontend,
        session: inout LLParseSession) throws -> PL0GrammarRecoverySyntax {
        try languageKit.artifact.requireFingerprint(prepared.grammarFingerprint)
        guard prepared.lexed.diagnostics.isEmpty else { session.reset(); throw PL0GrammarParserError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let captured = session.parseWithRecoverySyntax(parser: parser, stream: stream)
        return try projectRecovery(prepared, stream: stream, captured: captured, start: start, nativeReuse: session.metrics)
    }

    private func projectRecovery(_ prepared: PL0PreparedFrontend, stream: PL0EcosystemTokenStream,
        captured: LLRecoverySyntaxResult, start: ContinuousClock.Instant,
        nativeReuse: LLParserReuseMetrics? = nil) throws -> PL0GrammarRecoverySyntax {
        let recovery = captured.result
        let replay = try LLRecoveryReplay(stream: stream, edits: recovery.recoveryEdits)
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
            endOfInputOffset: stream.source.utf16.count, edits: replay.edits)
        // Panic recovery can abandon nonterminals. Its nominal 'recovered'
        // status alone must never certify that the proposed edits fix the input.
        // An accepted native run already proves the unmodified stream. Reparse
        // only repair replay; a second full parse would erase the work avoided.
        let tree = recovery.status == .accepted ? recovery.tree : try? parser.parse(stream: replay)
        let actions = try PL0RecoveryProjection.actions(recovery.recoveryEdits, tokens: stream.tokens,
                                                         endOfInput: stream.source.utf16.count)
        let diagnostics = recovery.diagnostics.map { PL0RecoveryProjection.diagnostic($0, source: stream.source) }
        let expectations = diagnostics.filter { !$0.expected.isEmpty }.map {
            ParseExpectation(offset: $0.range.location, kinds: $0.expected)
        }
        let model = RecoveryModel(actions: actions, expectations: expectations, diagnostics: diagnostics)
        let cst = try tree.map { native -> ConcreteSyntaxTree in
            let kinds = try (0..<replay.count).map { try PL0RecoveryProjection.kind(replay.terminal(at: $0).terminal) }
            var source = PL0SourceMapping(tokens: stream.tokens, kinds: kinds,
                                            source: stream.source, sourceMap: sourceMap)
            let derivation = try source.located(native)
            guard source.ordinal == replay.count else { throw PL0GrammarParserError.sourceLeafMismatch(source.ordinal) }
            let sites = PL0RecoveryProjection.statementSites(recovery, tokens: stream.tokens,
                                                              endOfInput: stream.source.utf16.count)
            let projected = try PL0CSTProjection(recoverySites: sites).project(derivation)
            // Whole-input recovery also consumed trailing skipped tokens. They
            // remain source text even though the validated grammar has no leaves
            // for them; only the Program envelope spans that complete input.
            let lower = stream.tokens.first?.range.location ?? projected.range.location
            let upper = stream.tokens.last?.range.end ?? lower
            let root = SyntaxNode(kind: projected.kind, range: .init(location: lower, length: upper - lower),
                                  origin: projected.origin, children: projected.children)
            return ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens, recoveryActions: actions)
        }
        // Partial adoption stays within proven assignment/condition value
        // frames, at authored boundaries and with no independent edits.
        // Unsupported contexts keep their explicit incomplete outcome.
        var partialCST: ConcreteSyntaxTree?
        if tree == nil, recovery.status == .recovered, !diagnostics.isEmpty,
           recovery.recoveryEdits.isEmpty, let syntax = captured.syntax,
           PL0PartialSyntax.supports(syntax, tokens: stream.tokens) {
            var source = PL0SourceMapping(tokens: stream.tokens, kinds: stream.tokens.map(\.kind),
                                            source: stream.source, sourceMap: sourceMap)
            let derivation = try source.located(syntax)
            guard source.ordinal == stream.count else { throw PL0GrammarParserError.sourceLeafMismatch(source.ordinal) }
            let root = try PL0CSTProjection().project(derivation)
            partialCST = ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens)
        }
        let nanoseconds = pl0ParsingNanoseconds(since: start)
        return PL0GrammarRecoverySyntax(recovery: recovery, validatedTree: tree,
            sourceMap: sourceMap,
            parse: cst.map { makeResult(prepared, tree: $0, diagnostics: diagnostics,
                                       recovery: model, nanoseconds: nanoseconds, recovering: true, nativeReuse: nativeReuse) },
            partialParse: partialCST.map { makeResult(prepared, tree: $0, diagnostics: diagnostics,
                recovery: model, nanoseconds: nanoseconds, recovering: true,
                nativeReuse: nativeReuse, availability: .partial) },
            elapsedNanoseconds: pl0ParsingNanoseconds(since: start), nativeReuse: nativeReuse)
    }
}

func pl0ParsingNanoseconds(since start: ContinuousClock.Instant) -> UInt64 {
    let duration = start.duration(to: .now).components
    return UInt64(max(0, duration.seconds)) * 1_000_000_000
        + UInt64(max(0, duration.attoseconds) / 1_000_000_000)
}

internal extension PL0GrammarParser {
    /// Total legacy result with a source-retaining envelope, not a guessed CST.
    /// No compiler input or semantic role is fabricated when projection abstains.
    static func unavailable(_ prepared: PL0PreparedFrontend, languageKit: PL0LanguageKit,
        diagnostics: [ParseDiagnostic], nativeReuse: LLParserReuseMetrics? = nil,
        nanoseconds: UInt64) -> PL0ParseResult {
        let source = prepared.sourceSnapshot
        let root = SyntaxNode(kind: "Program", range: .init(location: 0, length: source.utf16Count),
            origin: .recovered, children: [SyntaxNode(kind: "UnavailableSyntax",
                range: .init(location: 0, length: source.utf16Count), origin: .recovered)])
        let errors = diagnostics.isEmpty
            ? [ParseDiagnostic(severity: .error, message: "No validated PL/0 syntax is available", range: .zero)]
            : diagnostics
        return PL0ParseResult(version: source.revision.rawValue,
            parser: .init(id: "grammar-ll", displayName: "Grammar LL",
                capabilities: [.deterministicTree, .errorRecovery, .expectedTokens, .incremental]),
            grammarArtifact: languageKit.artifact.grammarIdentity,
            tokens: prepared.lexed.tokens, losslessTokens: prepared.lexed.losslessTokens,
            syntaxTree: ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens),
            diagnostics: errors, recovery: .init(actions: [], expectations: [], diagnostics: errors),
            metrics: .init(sourceLength: source.utf16Count, tokenCount: max(0, prepared.lexed.tokens.count - 1),
                lexingNanoseconds: prepared.lexingNanoseconds, parsingNanoseconds: nanoseconds,
                recoveryCount: 0, incrementalLexing: prepared.lexMetrics,
                incrementalParsing: .init(reusedNodeCount: 0, reusedTokenCount: nativeReuse?.reusedTokens ?? 0,
                    parsedNodeCount: root.nodeCount, incremental: (nativeReuse?.reusedRules ?? 0) > 0)),
            syntaxAvailability: .diagnosticsOnly)
    }
}

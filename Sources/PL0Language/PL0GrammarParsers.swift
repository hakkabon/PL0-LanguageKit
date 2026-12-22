import Earley_Parser
import Foundation
import Grammar
import IncrementalParsing
import Lexer
import LR_Parsing
import Parser

public struct GrammarRecognition: Sendable, Equatable {
    public let accepted: Bool
    public let consumedTokenCount: Int
    public let configurationCount: Int
    public let maximumFrontierSize: Int
    public init(accepted: Bool, consumedTokenCount: Int,
                configurationCount: Int, maximumFrontierSize: Int) {
        self.accepted = accepted
        self.consumedTokenCount = consumedTokenCount
        self.configurationCount = configurationCount
        self.maximumFrontierSize = maximumFrontierSize
    }
}

public enum LRTraceAction: String, Sendable { case shift, reduce, accept, error, reuse }
public struct LRTraceEvent: Sendable, Equatable, Identifiable {
    public let id: Int
    public let action: LRTraceAction
    public let tokenIndex: Int
    public let state: Int
    public let detail: String
    public let stackDepth: Int
}
public struct LRParseArtifact: Sendable, Equatable {
    /// Execution status distinguishes syntax rejection, conflicts and budget
    /// exhaustion. Editing diagnostics still come from the grammar-driven CST path.
    public let outcome: LRRuntimeOutcome
    public let recognition: GrammarRecognition
    public let root: SyntaxNode?
    public let trace: [LRTraceEvent]
    public let reusedTokenCount: Int
    public let incrementalEvidence: IncrementalExecutionEvidence
}

public enum EarleyTraceAction: String, Sendable { case predict, scan, complete, accept, reuse }
public struct EarleyTraceEvent: Sendable, Equatable, Identifiable {
    public let id: Int
    public let action: EarleyTraceAction
    public let chartIndex: Int
    public let production: String
    public let dot: Int
    public let origin: Int
}
public struct EarleyParseArtifact: Sendable, Equatable {
    public let recognition: GrammarRecognition
    /// Native packed nodes, pivots and edges remain owned by Parser. Token
    /// extents refer to the input stream; use ParseRecoverySourceMap for source coordinates.
    public let forest: Parser.ParseForestSnapshot?
    public let trace: [EarleyTraceEvent]
    public let reusedChartColumnCount: Int
    public let incrementalEvidence: IncrementalExecutionEvidence
}
public enum ParserAlgorithmArtifact: Sendable, Equatable {
    case lr(LRParseArtifact)
    case earley(EarleyParseArtifact)
}

/// PL/0 projection over LR-Parsing's real generated SLR engine.
public struct LRPL0Parser: PL0ParserProtocol {
    public let descriptor = ParserDescriptor(
        id: "slr-1", displayName: "Ecosystem SLR(1)",
        capabilities: [.deterministicTree, .errorRecovery, .expectedTokens, .incremental])
    public let languageKit: PL0LanguageKit
    public init(languageKit: PL0LanguageKit = .bundled) { self.languageKit = languageKit }
    public func recognize(_ input: ParserInput) -> GrammarRecognition { parseDetailed(input).recognition }
    public func parseDetailed(_ input: ParserInput) -> LRParseArtifact {
        var parser = IncrementalLRPL0Parser(languageKit: languageKit)
        return parser.parse(input)
    }
    /// Canonical compatibility CST only. Native recognition and inspection
    /// remain explicit through recognize, parseDetailed and document sessions.
    public func parse(_ input: ParserInput) -> ParserOutput {
        PL0Frontend(languageKit: languageKit).output(input)
    }
}

/// PL/0 projection over Earley-Parser's real chart parser and portable SPPF.
public struct EarleyPL0Parser: PL0ParserProtocol {
    public let descriptor = ParserDescriptor(
        id: "earley", displayName: "Ecosystem Earley",
        capabilities: [.deterministicTree, .errorRecovery, .expectedTokens, .ambiguity])
    public let languageKit: PL0LanguageKit
    public init(languageKit: PL0LanguageKit = .bundled) { self.languageKit = languageKit }
    public func recognize(_ input: ParserInput) -> GrammarRecognition { parseDetailed(input).recognition }
    public func parseDetailed(_ input: ParserInput) -> EarleyParseArtifact {
        EcosystemPL0Engines.earley(input, languageKit: languageKit)
    }
    /// Canonical compatibility CST only. Native recognition and inspection
    /// remain explicit through recognize, parseDetailed and document sessions.
    public func parse(_ input: ParserInput) -> ParserOutput {
        PL0Frontend(languageKit: languageKit).output(input)
    }
}

/// Both cold and warm LR artifacts project this one native execution. The
/// grammar-driven parser remains responsible for the separate editing CST/recovery.
public struct IncrementalLRPL0Parser: Sendable {
    private let runtime = LRIncrementalRuntime()
    private let table: LRRuntimeTable
    private let stepLimit: Int?

    public init(languageKit: PL0LanguageKit = .bundled, stepLimit: Int? = nil) {
        self.stepLimit = stepLimit
        table = LR_Parsing.LRParser(
            grammar: pl0EcosystemGrammar(languageKit.artifact), algorithm: .slr)
            .incrementalRuntimeTable()
    }

    public mutating func parse(_ input: ParserInput) -> LRParseArtifact {
        do {
            let stream = try PL0EcosystemTokenStream(input)
            let sourceMap = try ParseRecoverySourceMap(
                originalTokenRanges: stream.tokens.map(\.range),
                endOfInputOffset: stream.source.utf16.count)
            let native = runtime.parse(stream.tokens.map { $0.kind.grammarName }, table: table,
                stepLimit: stepLimit ?? table.recommendedStepLimit(tokenCount: stream.count))
            let result = native.result
            let root = try result.tree?.syntaxTree(sourceMap: sourceMap) {
                PL0TokenKind(grammarName: $0)?.rawValue ?? $0
            }
            var trace = result.frames.enumerated().map { index, frame in
                let action: LRTraceAction = switch frame.kind {
                case .shift: .shift
                case .reduce: .reduce
                case .accept: .accept
                case .unknown, .error, .recovery, .conflict, .limit: .error
                }
                return LRTraceEvent(id: index + 1, action: action,
                    tokenIndex: frame.tokenIndex ?? 0, state: frame.state,
                    detail: frame.action, stackDepth: frame.stateStackDepth)
            }
            if native.resumedAtToken > 0 {
                let checkpoint = result.checkpoints.first { $0.tokenIndex == native.resumedAtToken }
                trace.insert(LRTraceEvent(id: 0, action: .reuse, tokenIndex: native.resumedAtToken,
                    state: checkpoint?.states.last ?? 0, detail: "native LR stack checkpoint",
                    stackDepth: native.reusedStateCount), at: 0)
            }
            let consumed = result.frames.lazy.filter { $0.kind == .shift }
                .compactMap { $0.tokenIndex.map { $0 + 1 } }.max() ?? 0
            return LRParseArtifact(outcome: result.outcome,
                recognition: GrammarRecognition(accepted: result.outcome == .accepted,
                    consumedTokenCount: consumed, configurationCount: result.frames.count,
                    maximumFrontierSize: result.frames.lazy.map(\.stateStackDepth).max() ?? 0),
                root: root, trace: trace, reusedTokenCount: native.resumedAtToken,
                incrementalEvidence: native.evidence)
        } catch {
            // Invalid source coordinates cannot be repaired by inventing spans.
            // Discard resident state before the next authoritative execution.
            runtime.reset()
            let message = String(describing: error)
            return LRParseArtifact(outcome: .rejected(message: message, expected: []),
                recognition: GrammarRecognition(accepted: false, consumedTokenCount: 0,
                    configurationCount: 0, maximumFrontierSize: 0), root: nil,
                trace: [LRTraceEvent(id: 0, action: .error, tokenIndex: 0, state: 0,
                    detail: message, stackDepth: 0)], reusedTokenCount: 0,
                incrementalEvidence: .init(strategy: .fallback,
                    fallback: .init(code: "pl0.lr.invalidProjectionInput", detail: message)))
        }
    }

    public mutating func reset() { runtime.reset() }
}

public struct IncrementalEarleyPL0Parser: Sendable {
    private let session: EarleyIncrementalSession
    private let languageKit: PL0LanguageKit
    public init(languageKit: PL0LanguageKit = .bundled) {
        self.languageKit = languageKit
        session = EarleyIncrementalSession(
            grammar: pl0EcosystemGrammar(languageKit.artifact))
    }
    public mutating func parse(_ input: ParserInput) -> EarleyParseArtifact {
        do {
            let stream = try PL0EcosystemTokenStream(input)
            let parsed = try session.parse(
                stream: stream,
                tokenIdentities: stream.tokens.map {
                    EarleyTokenIdentity($0.id)
                })
            return try EcosystemPL0Engines.earleyArtifact(
                result: parsed.result,
                stream: stream,
                reusedChartColumnCount: parsed.reusedChartColumnCount,
                evidence: parsed.evidence)
        } catch {
            return EcosystemPL0Engines.rejectedEarley(evidence: .init(
                strategy: .fallback,
                fallback: .init(
                    code: "pl0.earley.incrementalFailure",
                    detail: String(describing: error))))
        }
    }
    public mutating func reset() { session.reset() }
}

private enum EcosystemPL0Engines {
    static func earley(_ input: ParserInput, languageKit: PL0LanguageKit) -> EarleyParseArtifact {
        do {
            let stream = try PL0EcosystemTokenStream(input)
            let parser = Earley_Parser.EarleyParser(grammar: pl0EcosystemGrammar(languageKit.artifact))
            let result = try parser.parse(stream: stream)
            return try earleyArtifact(
                result: result, stream: stream, reusedChartColumnCount: 0,
                evidence: .init(
                    strategy: .full,
                    measurements: [.init(
                        dimension: .chartColumns, reused: 0,
                        rebuilt: result.isSuccessful ? stream.tokens.count + 1 : 0,
                        strategy: "full-chart")]))
        } catch {
            return rejectedEarley(evidence: .init(strategy: .full))
        }
    }

    static func earleyArtifact(
        result: Parser.ParseResult<Earley_Parser.NodeLabel>,
        stream: PL0EcosystemTokenStream,
        reusedChartColumnCount: Int,
        evidence: IncrementalExecutionEvidence
    ) throws -> EarleyParseArtifact {
        let snapshot = try result.sppfGraph?.portableSnapshot()
        var trace = projectEarleyTrace(snapshot, accepted: result.isSuccessful)
        if reusedChartColumnCount > 0 {
            trace.insert(.init(
                id: -1, action: .reuse,
                chartIndex: reusedChartColumnCount - 1,
                production: "native Earley chart prefix",
                dot: 0, origin: 0), at: 0)
        }
        return EarleyParseArtifact(
            recognition: GrammarRecognition(
                accepted: result.isSuccessful,
                consumedTokenCount: result.isSuccessful ? stream.tokens.count : 0,
                configurationCount: max(result.bsr.count, trace.count),
                maximumFrontierSize: snapshot?.nodes.count ?? 0),
            forest: snapshot,
            trace: trace,
            reusedChartColumnCount: reusedChartColumnCount,
            incrementalEvidence: evidence)
    }

    static func rejectedEarley(
        evidence: IncrementalExecutionEvidence
    ) -> EarleyParseArtifact {
        EarleyParseArtifact(
            recognition: GrammarRecognition(
                accepted: false, consumedTokenCount: 0,
                configurationCount: 1, maximumFrontierSize: 0),
            forest: nil, trace: [], reusedChartColumnCount: 0,
            incrementalEvidence: evidence)
    }


}

public struct PL0EcosystemTokenStream: TokenStream {
    public let source: String
    public let tokens: [PL0Token]
    private let stream: TypedTokenStream<PL0Token>

    public init(_ input: ParserInput) throws {
        tokens = input.tokens.filter { $0.kind != .endOfFile }
        // Source synthesis is retained only for legacy callers lacking source.
        // The shared adapter always receives the chosen source explicitly.
        source = input.source ?? reconstructedSource(tokens)
        do {
            stream = try TypedTokenStream(source: source, tokens: tokens,
                range: { $0.range.location..<$0.range.end }, terminal: { token in
                    // Preserve PL/0's deferred lexical failure at terminal access.
                    guard token.kind != .invalid else { throw PL0EcosystemAdapterError.invalidToken }
                    return Terminal(string: token.kind.grammarName)
                })
        } catch {
            throw PL0EcosystemAdapterError.invalidSourceRange
        }
    }
    public var count: Int { stream.count }
    public func terminal(at position: Int) throws -> (terminal: Terminal, range: Range<String.Index>) {
        try stream.terminal(at: position)
    }
}
private enum PL0EcosystemAdapterError: Error { case invalidSourceRange, invalidToken }

public func pl0EcosystemGrammar(_ artifact: PL0GrammarArtifact) -> Grammar {
    Grammar(productions: artifact.productions.map { production in
        Production(goal: NonTerminal(name: production.lhs), rule: production.rhs.map { symbol in
            switch symbol {
            case .terminal(let name, _): .terminal(Terminal(string: name))
            case .nonterminal(let name): .nonTerminal(NonTerminal(name: name))
            }
        })
    }, start: NonTerminal(name: artifact.startSymbol), lexicalTokens: [:])
}

private func projectEarleyTrace(_ snapshot: Parser.ParseForestSnapshot?,
                                accepted: Bool) -> [EarleyTraceEvent] {
    guard let snapshot else { return [] }
    var trace = snapshot.nodes.enumerated().map { index, node in
        let action: EarleyTraceAction = switch node.kind {
        case .token: .scan
        case .symbol: .predict
        case .intermediate, .packed: .complete
        }
        return EarleyTraceEvent(id: index, action: action, chartIndex: node.rightExtent,
            production: node.label ?? node.productionID?.rawValue ?? node.kind.rawValue,
            dot: node.position ?? 0, origin: node.leftExtent)
    }
    if accepted {
        trace.append(EarleyTraceEvent(id: trace.count, action: .accept,
            chartIndex: snapshot.nodes.map(\.rightExtent).max() ?? 0,
            production: "Program", dot: 0, origin: 0))
    }
    return trace
}

private func reconstructedSource(_ tokens: [PL0Token]) -> String {
    var units = Array(repeating: UInt16(32), count: tokens.map(\.range.end).max() ?? 0)
    for token in tokens {
        let lexeme = Array(token.lexeme.utf16)
        guard token.range.location + lexeme.count <= units.count else { continue }
        units.replaceSubrange(token.range.location..<(token.range.location + lexeme.count), with: lexeme)
    }
    return String(decoding: units, as: UTF16.self)
}

private extension PL0Frontend {
    /// Direct protocol callers can omit source; reuse the existing coordinate
    /// reconstruction and their original typed tokens, without a second lexer.
    func output(_ input: ParserInput) -> ParserOutput {
        let source = input.source ?? reconstructedSource(input.tokens)
        let prepared = PL0PreparedFrontend(sourceSnapshot: .init(text: source), change: nil,
            lexed: .init(tokens: input.tokens, diagnostics: input.lexicalDiagnostics),
            languageKit: languageKit, lexingNanoseconds: 0,
            lexMetrics: .init(scannedUTF16Length: source.utf16.count, generatedTokenCount: input.tokens.count,
                reusedPrefixTokenCount: 0, reusedSuffixTokenCount: 0, converged: false, incremental: false))
        let parsed = parse(prepared)
        return ParserOutput(syntaxTree: parsed.syntaxTree, diagnostics: parsed.diagnostics,
            recovery: parsed.recovery, reuseMetrics: parsed.metrics.incrementalParsing)
    }
}

import Foundation
import IncrementalParsing
import LL_Parsing

/// Existing selectable editing engines. Full cross-engine comparisons live
/// in the optional PL0Experiments product.
public enum ParserEngine: String, Sendable, CaseIterable, Hashable {
    case referenceLL = "Reference LL"
    case generatedLR = "Generated SLR(1)"
    case earley = "Earley Chart"
}

/// Hand-written correctness oracle for the controlled PL/0 grammar. It is
/// intentionally conventional and deterministic so generated and generalized
/// parsers have an uncomplicated result to compare against.
public struct ReferencePL0Parser: PL0ParserProtocol {
    public let descriptor = ParserDescriptor(
        id: "reference-ll",
        displayName: "Reference LL",
        capabilities: [.deterministicTree, .errorRecovery, .expectedTokens, .incremental])

    public init() {}

    public func parse(_ input: ParserInput) -> ParserOutput {
        parse(input, reusing: nil).output
    }

    func parse(_ input: ParserInput,
               reusing cache: ReferenceParserCache?) -> ReferenceParserRun {
        let parser = ReferenceParser(tokens: normalized(input.tokens),
                                     lexicalDiagnostics: input.lexicalDiagnostics,
                                     previousCache: cache)
        let output = parser.parseProgram()
        return ReferenceParserRun(output: output, cache: parser.resultCache)
    }

    private func normalized(_ tokens: [PL0Token]) -> [PL0Token] {
        guard tokens.last?.kind != .endOfFile else { return tokens }
        let last = tokens.last
        let offset = last?.range.end ?? 0
        let line = last?.location.line ?? 1
        let column = (last?.location.column ?? 1) + (last?.range.length ?? 0)
        let eof = PL0Token(id: "reference:eof:\(offset)", kind: .endOfFile, lexeme: "",
                           range: SourceRange(location: offset, length: 0),
                           location: SourceLocation(offset: offset, line: line, column: column))
        return tokens + [eof]
    }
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

    init(snapshot: SourceSnapshot, lexed: LexResult,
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

/// Shared PL/0 front end used by every experimental client. Preparation is
/// separated from parsing so all parser engines can consume one authoritative
/// source snapshot and tokenization.
/// One canonical CST cache and only the selected supplementary engine. Native
/// evidence describes that engine; canonical reuse describes the editing CST.
struct PL0ParserState: Sendable {
    enum Supplementary: Sendable {
        case none
        case lr(IncrementalLRPL0Parser)
        case earley(IncrementalEarleyPL0Parser)
    }
    let engine: ParserEngine
    let languageKit: PL0LanguageKit
    var canonicalCache: ReferenceParserCache?
    private(set) var supplementary: Supplementary

    init(engine: ParserEngine, languageKit: PL0LanguageKit) {
        self.engine = engine
        self.languageKit = languageKit
        switch engine {
        case .referenceLL: supplementary = .none
        case .generatedLR: supplementary = .lr(IncrementalLRPL0Parser(languageKit: languageKit))
        case .earley: supplementary = .earley(IncrementalEarleyPL0Parser(languageKit: languageKit))
        }
    }

    mutating func reset() {
        canonicalCache = nil
        switch supplementary {
        case .none: break
        case .lr(var parser): parser.reset(); supplementary = .lr(parser)
        case .earley(var parser): parser.reset(); supplementary = .earley(parser)
        }
    }

    mutating func parse(_ input: ParserInput) -> (ParserOutput, ParserDescriptor, ParserAlgorithmArtifact?) {
        let run = ReferencePL0Parser().parse(input, reusing: canonicalCache)
        canonicalCache = run.cache
        switch supplementary {
        case .none:
            return (run.output, ReferencePL0Parser().descriptor, nil)
        case .lr(var parser):
            let artifact = parser.parse(input)
            supplementary = .lr(parser)
            return (run.output, LRPL0Parser(languageKit: languageKit).descriptor, .lr(artifact))
        case .earley(var parser):
            let artifact = parser.parse(input)
            supplementary = .earley(parser)
            return (run.output, EarleyPL0Parser(languageKit: languageKit).descriptor, .earley(artifact))
        }
    }
}

public struct PL0Frontend: Sendable {
    public let engine: ParserEngine
    public let languageKit: PL0LanguageKit

    public init(engine: ParserEngine = .referenceLL,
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
        let snapshot = prepared.sourceSnapshot
        let lexed = prepared.lexed
        let clock = ContinuousClock()
        let parseStart = clock.now
        let (parsed, descriptor, algorithmArtifact) = state.parse(prepared.input)
        let parseDuration = parseStart.duration(to: clock.now)
        return ParseResult(
            version: snapshot.revision.rawValue, parser: descriptor,
            grammarArtifact: languageKit.artifact.grammarIdentity,
            tokens: lexed.tokens, losslessTokens: lexed.losslessTokens,
            syntaxTree: parsed.syntaxTree,
            diagnostics: parsed.diagnostics, recovery: parsed.recovery,
            metrics: ParseMetrics(
                sourceLength: snapshot.text.utf16.count,
                tokenCount: max(0, lexed.tokens.count - 1),
                lexingNanoseconds: prepared.lexingNanoseconds,
                parsingNanoseconds: Self.nanoseconds(parseDuration),
                recoveryCount: parsed.recoveryActions.count,
                incrementalLexing: prepared.lexMetrics,
                incrementalParsing: parsed.reuseMetrics),
            algorithmArtifact: algorithmArtifact)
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
    private var semanticAnalyzer = PL0IncrementalSemanticAnalyzer()

    public init(engine: ParserEngine = .referenceLL,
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
            semanticAnalyzer.reset()
        }
        let prepared = PL0PreparedFrontend(
            sourceSnapshot: snapshot, change: change, lexed: tokenized.lexed,
            languageKit: frontend.languageKit,
            lexingNanoseconds: nanoseconds, lexMetrics: tokenized.metrics)
        lastPrepared = prepared
        let result = frontend.parse(prepared, state: &parserState)
        lastParse = result
        lastParseSnapshot = snapshot
        lastAnalysis = nil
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
        semanticAnalyzer.reset()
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
        let semantics = semanticAnalyzer.analyze(prepared, parse: parsed)
        let analysis = PL0Analysis(prepared: prepared, parse: parsed,
                                   semantics: semantics)
        lastAnalysis = analysis
        return analysis
    }
}

private final class ReferenceParser {
    private let tokens: [PL0Token]
    private var index = 0
    private var diagnostics: [ParseDiagnostic]
    private var recoveries: [RecoveryAction] = []
    private var expectations: [ParseExpectation] = []
    private var memoizer: ReferenceParserMemoizer
    private var reusedNodeCount = 0
    private var reusedTokenCount = 0

    var resultCache: ReferenceParserCache { memoizer.result }

    init(tokens: [PL0Token], lexicalDiagnostics: [ParseDiagnostic],
         previousCache: ReferenceParserCache?) {
        self.tokens = tokens
        self.diagnostics = lexicalDiagnostics
        self.memoizer = ReferenceParserMemoizer(previous: previousCache)
    }

    private var current: PL0Token { tokens[min(index, tokens.count - 1)] }
    private var previous: PL0Token { tokens[max(0, index - 1)] }

    func parseProgram() -> ParserOutput {
        let start = current.range.location
        let block = parseBlock()
        _ = expect(.period, message: "A PL/0 program must end with '.'")
        while current.kind != .endOfFile {
            deleteCurrent("Unexpected token after program terminator")
        }
        let root = SyntaxNode(kind: "Program", range: range(from: start), children: [block])
        let reuseMetrics = ParserReuseMetrics(
            reusedNodeCount: reusedNodeCount,
            reusedTokenCount: reusedTokenCount,
            parsedNodeCount: max(0, root.nodeCount - reusedNodeCount),
            incremental: memoizer.isIncremental)
        // PL/0 diagnostics use revision-local source coordinates for their
        // public IDs. Cached diagnostics retain their original IDs internally.
        let publishedDiagnostics = diagnostics.map {
            ParseDiagnostic(severity: $0.severity, message: $0.message,
                            range: $0.range, expected: $0.expected)
        }
        let recovery = RecoveryModel(actions: recoveries,
                                     expectations: expectations,
                                     diagnostics: publishedDiagnostics)
        let syntaxTree = ConcreteSyntaxTree(root: root, sourceTokens: tokens,
                                            recoveryActions: recoveries)
        return ParserOutput(syntaxTree: syntaxTree, diagnostics: publishedDiagnostics,
                            recovery: recovery,
                            reuseMetrics: reuseMetrics)
    }

    private func parseBlock() -> SyntaxNode {
        memoized(.block) { parseBlockBody() }
    }

    private func parseBlockBody() -> SyntaxNode {
        let start = current.range.location
        var children: [SyntaxNode] = []
        if match(.const) {
            let declarationStart = previous.range.location
            var definitions: [SyntaxNode] = []
            repeat {
                let definitionStart = current.range.location
                var parts: [SyntaxNode] = []
                if current.kind == .identifier {
                    parts.append(SyntaxNode(kind: "DeclarationName", range: current.range))
                }
                _ = expect(.identifier, message: "Expected a name in constant declaration")
                _ = expect(.equal, message: "Expected '=' after constant name")
                if current.kind == .number {
                    parts.append(SyntaxNode(kind: "Number", range: current.range))
                }
                _ = expect(.number, message: "Expected a number as constant value")
                definitions.append(SyntaxNode(kind: "ConstDefinition", range: range(from: definitionStart), children: parts))
            } while match(.comma)
            _ = expect(.semicolon, message: "Expected ';' after constant declarations")
            children.append(SyntaxNode(kind: "ConstDeclaration",
                                       range: range(from: declarationStart), children: definitions))
        }
        if match(.varKeyword) {
            let declarationStart = previous.range.location
            var names: [SyntaxNode] = []
            repeat {
                if current.kind == .identifier {
                    names.append(SyntaxNode(kind: "DeclarationName", range: current.range))
                }
                _ = expect(.identifier, message: "Expected a name in variable declaration")
            } while match(.comma)
            _ = expect(.semicolon, message: "Expected ';' after variable declarations")
            children.append(SyntaxNode(kind: "VarDeclaration",
                                       range: range(from: declarationStart), children: names))
        }
        while match(.procedure) {
            let procedureStart = previous.range.location
            let name = current.kind == .identifier
                ? SyntaxNode(kind: "DeclarationName", range: current.range) : nil
            _ = expect(.identifier, message: "Expected procedure name")
            _ = expect(.semicolon, message: "Expected ';' before procedure body")
            let body = parseBlock()
            _ = expect(.semicolon, message: "Expected ';' after procedure body")
            children.append(SyntaxNode(kind: "ProcedureDeclaration",
                                       range: range(from: procedureStart), children: (name.map { [$0] } ?? []) + [body]))
        }
        children.append(parseStatement())
        return SyntaxNode(kind: "Block", range: range(from: start), children: children)
    }

    private func parseStatement() -> SyntaxNode {
        memoized(.statement) { parseStatementBody() }
    }

    private func parseStatementBody() -> SyntaxNode {
        let start = current.range.location
        switch current.kind {
        case .identifier:
            let target = SyntaxNode(kind: "AssignmentTarget", range: current.range)
            advance()
            _ = expect(.assign, message: "Expected ':=' after variable name")
            let expression = parseExpression()
            return SyntaxNode(kind: "Assignment", range: range(from: start),
                              children: [target, expression])
        case .call:
            advance()
            let target = current.kind == .identifier
                ? SyntaxNode(kind: "ProcedureReference", range: current.range) : nil
            _ = expect(.identifier, message: "Expected procedure name after 'call'")
            return SyntaxNode(kind: "Call", range: range(from: start), children: target.map { [$0] } ?? [])
        case .begin:
            advance()
            var statements: [SyntaxNode] = []
            if current.kind != .end { statements.append(parseStatement()) }
            while current.kind != .end && current.kind != .endOfFile {
                if match(.semicolon) {
                    statements.append(parseStatement())
                } else if isStatementStart(current.kind) {
                    report("Expected ';' between statements", at: current.range,
                           expected: [.semicolon])
                    recoveries.append(.insert(kind: .semicolon,
                                              at: current.range.location))
                    statements.append(parseStatement())
                } else {
                    deleteCurrent("Unexpected token inside compound statement",
                                  expected: [.semicolon, .end])
                }
            }
            _ = expect(.end, message: "Expected 'end' to close compound statement")
            return SyntaxNode(kind: "BeginStatement", range: range(from: start),
                              children: statements)
        case .ifKeyword:
            advance()
            let condition = parseCondition()
            _ = expect(.then, message: "Expected 'then' after condition")
            let statement = parseStatement()
            return SyntaxNode(kind: "IfStatement", range: range(from: start),
                              children: [condition, statement])
        case .whileKeyword:
            advance()
            let condition = parseCondition()
            _ = expect(.doKeyword, message: "Expected 'do' after while condition")
            let statement = parseStatement()
            return SyntaxNode(kind: "WhileStatement", range: range(from: start),
                              children: [condition, statement])
        case .invalid:
            deleteCurrent("Invalid token in statement")
            return SyntaxNode(kind: "ErrorStatement", range: range(from: start),
                              origin: .recovered)
        case .semicolon, .end, .period, .endOfFile:
            return SyntaxNode(kind: "EmptyStatement",
                              range: SourceRange(location: start, length: 0))
        default:
            let unexpected = current
            deleteCurrent("Expected a statement", expected: statementStarts)
            if isStatementStart(current.kind) {
                let statement = parseStatement()
                return SyntaxNode(kind: "RecoveredStatement", range: range(from: start),
                                  origin: .recovered, children: [statement])
            }
            return SyntaxNode(kind: "ErrorStatement", range: unexpected.range,
                              origin: .recovered)
        }
    }

    private func parseCondition() -> SyntaxNode {
        memoized(.condition) { parseConditionBody() }
    }

    private func parseConditionBody() -> SyntaxNode {
        let start = current.range.location
        if match(.odd) {
            let expression = parseExpression()
            return SyntaxNode(kind: "OddCondition", range: range(from: start),
                              children: [expression])
        }
        let left = parseExpression()
        let relation = current.kind.isRelationalOperator
            ? SyntaxNode(kind: "RelationOperator", range: current.range) : nil
        if current.kind.isRelationalOperator { advance() }
        else {
            report("Expected a comparison operator in condition", at: current.range,
                   expected: relationalOperators)
            recoveries.append(.insert(kind: .equal, at: current.range.location))
        }
        let right = parseExpression()
        return SyntaxNode(kind: "Comparison", range: range(from: start),
                          children: [left] + (relation.map { [$0] } ?? []) + [right])
    }

    private func parseExpression() -> SyntaxNode {
        memoized(.expression) { parseExpressionBody() }
    }

    private func parseExpressionBody() -> SyntaxNode {
        let start = current.range.location
        var children: [SyntaxNode] = []
        if current.kind == .plus || current.kind == .minus {
            children.append(SyntaxNode(kind: "UnaryOperator", range: current.range))
            advance()
        }
        children.append(parseTerm())
        while current.kind == .plus || current.kind == .minus {
            children.append(SyntaxNode(kind: "BinaryOperator", range: current.range))
            advance(); children.append(parseTerm())
        }
        return SyntaxNode(kind: "Expression", range: range(from: start), children: children)
    }

    private func parseTerm() -> SyntaxNode {
        memoized(.term) { parseTermBody() }
    }

    private func parseTermBody() -> SyntaxNode {
        let start = current.range.location
        var children = [parseFactor()]
        while current.kind == .star || current.kind == .slash {
            children.append(SyntaxNode(kind: "BinaryOperator", range: current.range))
            advance(); children.append(parseFactor())
        }
        return SyntaxNode(kind: "Term", range: range(from: start), children: children)
    }

    private func parseFactor() -> SyntaxNode {
        memoized(.factor) { parseFactorBody() }
    }

    private func parseFactorBody() -> SyntaxNode {
        let start = current.range.location
        switch current.kind {
        case .identifier:
            advance()
            return SyntaxNode(kind: "Identifier", range: range(from: start))
        case .number:
            advance()
            return SyntaxNode(kind: "Number", range: range(from: start))
        case .leftParen:
            advance()
            let expression = parseExpression()
            _ = expect(.rightParen, message: "Expected ')' after expression")
            return SyntaxNode(kind: "ParenthesizedExpression", range: range(from: start),
                              children: [expression])
        default:
            let offset = current.range.location
            let expected: [PL0TokenKind] = [.identifier, .number, .leftParen]
            if isExpressionFollower(current.kind) {
                report("Expected identifier, number, or parenthesized expression",
                       at: current.range, expected: expected)
                recoveries.append(.insert(kind: .identifier, at: offset))
            } else {
                deleteCurrent("Unexpected token in expression", expected: expected)
                if [.identifier, .number, .leftParen].contains(current.kind) {
                    let factor = parseFactor()
                    return SyntaxNode(kind: "RecoveredFactor", range: range(from: offset),
                                      origin: .recovered, children: [factor])
                }
            }
            return SyntaxNode(kind: "MissingFactor",
                              range: SourceRange(location: offset, length: 0),
                              origin: .recovered)
        }
    }

    /// Reuses a parse region only when its start token, every consumed token,
    /// and the following lookahead token retain their stable identities.
    /// Recovered regions carry their local diagnostics, expectations, and
    /// repair actions so reuse remains observationally equal to a fresh parse.
    private func memoized(_ rule: ReferenceParserRule,
                          _ parse: () -> SyntaxNode) -> SyntaxNode {
        let startIndex = index
        if let reuse = memoizer.reuse(rule: rule, tokens: tokens, at: startIndex) {
            index += reuse.consumedTokenCount
            reusedNodeCount += reuse.node.nodeCount
            reusedTokenCount += reuse.consumedTokenCount
            diagnostics.append(contentsOf: reuse.effects.diagnostics)
            recoveries.append(contentsOf: reuse.effects.recoveries)
            expectations.append(contentsOf: reuse.effects.expectations)
            return reuse.node
        }

        let diagnosticCount = diagnostics.count
        let recoveryCount = recoveries.count
        let expectationCount = expectations.count
        let node = parse()
        memoizer.record(
            rule: rule, tokens: tokens,
            startIndex: startIndex, endIndex: index,
            node: node,
            effects: LLRegionEffects(
                diagnostics: Array(diagnostics[diagnosticCount...]),
                recoveries: Array(recoveries[recoveryCount...]),
                expectations: Array(expectations[expectationCount...])))
        return node
    }

    @discardableResult
    private func expect(_ kind: PL0TokenKind, message: String) -> Bool {
        if match(kind) { return true }
        report(message, at: current.range, expected: [kind])
        recoveries.append(.insert(kind: kind, at: current.range.location))
        return false
    }

    private func match(_ kind: PL0TokenKind) -> Bool {
        guard current.kind == kind else { return false }
        advance()
        return true
    }

    private func advance() {
        if current.kind != .endOfFile { index += 1 }
    }

    private func deleteCurrent(_ message: String,
                               expected: [PL0TokenKind] = []) {
        guard current.kind != .endOfFile else { return }
        let token = current
        report(message, at: token.range, expected: expected)
        recoveries.append(.delete(token: token))
        advance()
    }

    private func report(_ message: String, at range: SourceRange,
                        expected: [PL0TokenKind] = []) {
        diagnostics.append(ParseDiagnostic(severity: .error, message: message,
                                           range: range, expected: expected))
        if !expected.isEmpty {
            let expectation = ParseExpectation(offset: range.location, kinds: expected)
            if !expectations.contains(expectation) { expectations.append(expectation) }
        }
    }

    private func range(from start: Int) -> SourceRange {
        let end = index > 0 ? previous.range.end : start
        return SourceRange(location: start, length: max(0, end - start))
    }

    private func isStatementStart(_ kind: PL0TokenKind) -> Bool {
        statementStarts.contains(kind)
    }

    private var statementStarts: [PL0TokenKind] {
        [.identifier, .call, .begin, .ifKeyword, .whileKeyword]
    }

    private var relationalOperators: [PL0TokenKind] {
        [.equal, .notEqual, .less, .lessEqual, .greater, .greaterEqual]
    }

    private func isExpressionFollower(_ kind: PL0TokenKind) -> Bool {
        [.plus, .minus, .star, .slash, .rightParen, .semicolon, .then,
         .doKeyword, .end, .period, .endOfFile].contains(kind)
    }
}

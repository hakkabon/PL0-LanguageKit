import Foundation
import IncrementalParsing
import LL_Parsing
import PL0Language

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

/// Oracle-only memo state. It deliberately owns no native inspector engines.
package struct PL0ReferenceParserState: Sendable {
    let languageKit: PL0LanguageKit
    private var cache: ReferenceParserCache?

    package init(languageKit: PL0LanguageKit) { self.languageKit = languageKit }

    mutating func parse(_ input: ParserInput) -> ParserOutput {
        let run = ReferencePL0Parser().parse(input, reusing: cache)
        cache = run.cache
        return run.output
    }
}

/// Independent syntax oracle over the same lexical preparation as production.
/// It is available only through the optional experiments product.
public struct PL0ReferenceFrontend: Sendable {
    public let languageKit: PL0LanguageKit
    public init(languageKit: PL0LanguageKit = .bundled) { self.languageKit = languageKit }

    public func prepare(_ snapshot: PL0Language.SourceSnapshot) -> PL0PreparedFrontend {
        PL0Frontend(languageKit: languageKit).prepare(snapshot)
    }
    public func prepare(_ snapshot: IncrementalParsing.SourceSnapshot) -> PL0PreparedFrontend {
        PL0Frontend(languageKit: languageKit).prepare(snapshot)
    }
    public func parse(_ snapshot: PL0Language.SourceSnapshot) -> ParseResult { parse(prepare(snapshot)) }
    public func parse(_ snapshot: IncrementalParsing.SourceSnapshot) -> ParseResult { parse(prepare(snapshot)) }
    public func parse(_ prepared: PL0PreparedFrontend) -> ParseResult {
        var state = PL0ReferenceParserState(languageKit: languageKit)
        return parse(prepared, state: &state)
    }
    package func parse(_ prepared: PL0PreparedFrontend, state: inout PL0ReferenceParserState) -> ParseResult {
        precondition(prepared.grammarFingerprint == languageKit.artifact.fingerprint
            && state.languageKit.artifact.grammarIdentity == languageKit.artifact.grammarIdentity,
            "Oracle state and lexical input must belong to this grammar")
        let start = ContinuousClock.now
        let parsed = state.parse(prepared.input)
        let elapsed = start.duration(to: .now).components
        let ns = UInt64(max(0, elapsed.seconds)) &* 1_000_000_000
            &+ UInt64(max(0, elapsed.attoseconds) / 1_000_000_000)
        return ParseResult(version: prepared.sourceSnapshot.revision.rawValue,
            parser: ReferencePL0Parser().descriptor, grammarArtifact: languageKit.artifact.grammarIdentity,
            tokens: prepared.lexed.tokens, losslessTokens: prepared.lexed.losslessTokens,
            syntaxTree: parsed.syntaxTree, diagnostics: parsed.diagnostics, recovery: parsed.recovery,
            metrics: .init(sourceLength: prepared.sourceSnapshot.utf16Count,
                tokenCount: max(0, prepared.lexed.tokens.count - 1),
                lexingNanoseconds: prepared.lexingNanoseconds, parsingNanoseconds: ns,
                recoveryCount: parsed.recoveryActions.count, incrementalLexing: prepared.lexMetrics,
                incrementalParsing: parsed.reuseMetrics))
    }
}

private final class ReferenceParser {
    private let tokens: [PL0Token]
    private var index = 0
    private var diagnostics: [PL0Language.ParseDiagnostic]
    private var recoveries: [PL0Language.RecoveryAction] = []
    private var expectations: [ParseExpectation] = []
    private var memoizer: ReferenceParserMemoizer
    private var reusedNodeCount = 0
    private var reusedTokenCount = 0

    var resultCache: ReferenceParserCache { memoizer.result }

    init(tokens: [PL0Token], lexicalDiagnostics: [PL0Language.ParseDiagnostic],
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
            PL0Language.ParseDiagnostic(severity: $0.severity, message: $0.message,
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
        diagnostics.append(PL0Language.ParseDiagnostic(severity: .error, message: message,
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

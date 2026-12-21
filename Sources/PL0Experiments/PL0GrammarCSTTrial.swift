import Foundation
import Grammar
import LL_Parsing
import Parser
import PL0Language

public enum PL0GrammarCSTTrialError: Error, Equatable, CustomStringConvertible {
    case lexicalFailure
    case recognitionRejected(String)
    case unsupportedProjection(rule: String, children: [String])
    case sourceLeafMismatch(Int)
    case unsupportedTerminal(String)

    public var description: String {
        switch self {
        case .lexicalFailure: "The grammar CST trial requires lexically valid input."
        case .recognitionRejected(let detail): "Native LL recognition rejected input: \(detail)"
        case .unsupportedProjection(let rule, let children):
            "Unsupported CST projection for \(rule): \(children.joined(separator: ", "))"
        case .sourceLeafMismatch(let index): "Native tree leaf does not match source token \(index)."
        case .unsupportedTerminal(let terminal): "No typed PL/0 terminal for \(terminal)."
        }
    }
}

/// Experiment separate from the production editing parser. `parse` requires
/// valid input; `parseRecovering` projects only a strictly validated repair.
/// Both assign the same semantic CST roles to a grammar-owned derivation, with
/// no reference-parser fallback. Stateless calls claim no native reuse; the
/// session overload reports actual accepted-rule work avoided.
/// Instances retain grammar configuration and should be used synchronously.
public struct PL0GrammarCSTTrial {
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
        guard prepared.lexed.diagnostics.isEmpty else { throw PL0GrammarCSTTrialError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let native: ParseTree
        do { native = try parser.parse(stream: stream) }
        catch { throw PL0GrammarCSTTrialError.recognitionRejected(String(describing: error)) }
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
                                                    endOfInputOffset: stream.source.utf16.count)
        var source = TrialSourceMapping(tokens: stream.tokens, kinds: stream.tokens.map(\.kind),
                                        source: stream.source, sourceMap: sourceMap)
        let derivation = try source.located(native)
        guard source.ordinal == stream.count else { throw PL0GrammarCSTTrialError.sourceLeafMismatch(source.ordinal) }
        let root = try TrialCSTProjection().project(derivation)
        let tree = ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens)
        let nanoseconds = trialNanoseconds(since: start)
        return makeResult(prepared, tree: tree, nanoseconds: nanoseconds)
    }

    /// One result contract for strict and recovered derivations. No reuse is
    /// claimed merely because grammar configuration or lexical tokens survive.
    private func makeResult(_ prepared: PL0PreparedFrontend, tree: ConcreteSyntaxTree,
        diagnostics: [PL0Language.ParseDiagnostic] = [],
        recovery: RecoveryModel = .init(actions: [], expectations: [], diagnostics: []),
        nanoseconds: UInt64, recovering: Bool = false,
        nativeReuse: LLParserReuseMetrics? = nil) -> PL0ParseResult {
        var capabilities: LanguageParserCapabilities = [.deterministicTree]
        if recovering { capabilities.formUnion([.errorRecovery, .expectedTokens]) }
        if nativeReuse != nil { capabilities.insert(.incremental) }
        return PL0ParseResult(version: prepared.sourceSnapshot.revision.rawValue,
            parser: .init(id: "grammar-ll-cst-trial", displayName: "Grammar LL CST trial",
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
                                          incremental: (nativeReuse?.reusedRules ?? 0) > 0)))
    }
}

/// Native recovery evidence plus the canonical CST when strict repair replay
/// and role projection succeed. Partial productions never become editing CSTs.
/// `validatedTree` exists only when the complete repaired stream parses strictly.
/// Inserted terminals have no authored identity in `sourceMap`.
public struct PL0GrammarRecoveryTrialResult {
    public let recovery: LLParseResult
    public let validatedTree: ParseTree?
    public let sourceMap: ParseRecoverySourceMap
    /// Only a strictly validated, shape-checked derivation produces editing
    /// syntax. Partial panic trees never enter semantic analysis through this API.
    public let parse: PL0ParseResult?
    /// Incomplete, read-only analysis for supported grammar-proven holes. It is
    /// deliberately separate from `parse` and never certifies whole-input syntax.
    public let partialAnalysis: PL0Analysis?
    public let elapsedNanoseconds: UInt64
    /// Native grammar-rule work avoided; canonical CST nodes are still projected.
    /// Nil for stateless runs. Recovered results never seed the next native memo.
    public let nativeReuse: LLParserReuseMetrics?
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

public extension PL0GrammarCSTTrial {
    /// Recovery policy remains owned by LL-Parsing. No reference parser result
    /// or token-scanning fallback contributes to this candidate's result.
    func parseRecovering(_ prepared: PL0PreparedFrontend) throws -> PL0GrammarRecoveryTrialResult {
        try languageKit.artifact.requireFingerprint(prepared.grammarFingerprint)
        guard prepared.lexed.diagnostics.isEmpty else { throw PL0GrammarCSTTrialError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let captured = parser.parseWithRecoverySyntax(stream: stream)
        return try projectRecovery(prepared, stream: stream, captured: captured, start: start)
    }

    /// Same recovery and CST projection with native accepted-rule memoization.
    func parseRecovering(_ prepared: PL0PreparedFrontend,
        session: inout LLParseSession) throws -> PL0GrammarRecoveryTrialResult {
        try languageKit.artifact.requireFingerprint(prepared.grammarFingerprint)
        guard prepared.lexed.diagnostics.isEmpty else { session.reset(); throw PL0GrammarCSTTrialError.lexicalFailure }
        let start = ContinuousClock.now
        let stream = try PL0EcosystemTokenStream(prepared.input)
        let captured = session.parseWithRecoverySyntax(parser: parser, stream: stream)
        return try projectRecovery(prepared, stream: stream, captured: captured, start: start, nativeReuse: session.metrics)
    }

    private func projectRecovery(_ prepared: PL0PreparedFrontend, stream: PL0EcosystemTokenStream,
        captured: LLRecoverySyntaxResult, start: ContinuousClock.Instant,
        nativeReuse: LLParserReuseMetrics? = nil) throws -> PL0GrammarRecoveryTrialResult {
        let recovery = captured.result
        let replay = try LLRecoveryReplay(stream: stream, edits: recovery.recoveryEdits)
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
            endOfInputOffset: stream.source.utf16.count, edits: replay.edits)
        // Panic recovery can abandon nonterminals. Its nominal 'recovered'
        // status alone must never certify that the proposed edits fix the input.
        // An accepted native run already proves the unmodified stream. Reparse
        // only repair replay; a second full parse would erase the work avoided.
        let tree = recovery.status == .accepted ? recovery.tree : try? parser.parse(stream: replay)
        let actions = try TrialRecoveryProjection.actions(recovery.recoveryEdits, tokens: stream.tokens,
                                                         endOfInput: stream.source.utf16.count)
        let diagnostics = recovery.diagnostics.map { TrialRecoveryProjection.diagnostic($0, source: stream.source) }
        let expectations = diagnostics.filter { !$0.expected.isEmpty }.map {
            ParseExpectation(offset: $0.range.location, kinds: $0.expected)
        }
        let model = RecoveryModel(actions: actions, expectations: expectations, diagnostics: diagnostics)
        let cst = try tree.map { native -> ConcreteSyntaxTree in
            let kinds = try (0..<replay.count).map { try TrialRecoveryProjection.kind(replay.terminal(at: $0).terminal) }
            var source = TrialSourceMapping(tokens: stream.tokens, kinds: kinds,
                                            source: stream.source, sourceMap: sourceMap)
            let derivation = try source.located(native)
            guard source.ordinal == replay.count else { throw PL0GrammarCSTTrialError.sourceLeafMismatch(source.ordinal) }
            let sites = TrialRecoveryProjection.statementSites(recovery, tokens: stream.tokens,
                                                              endOfInput: stream.source.utf16.count)
            let projected = try TrialCSTProjection(recoverySites: sites).project(derivation)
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
           TrialPartialSyntax.supports(syntax, tokens: stream.tokens) {
            var source = TrialSourceMapping(tokens: stream.tokens, kinds: stream.tokens.map(\.kind),
                                            source: stream.source, sourceMap: sourceMap)
            let derivation = try source.located(syntax)
            guard source.ordinal == stream.count else { throw PL0GrammarCSTTrialError.sourceLeafMismatch(source.ordinal) }
            let root = try TrialCSTProjection().project(derivation)
            partialCST = ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens)
        }
        let nanoseconds = trialNanoseconds(since: start)
        let partialAnalysis = partialCST.map { tree -> PL0Analysis in
            let parsed = makeResult(prepared, tree: tree, diagnostics: diagnostics,
                                    recovery: model, nanoseconds: nanoseconds, recovering: true, nativeReuse: nativeReuse)
            return PL0Analysis(prepared: prepared, parse: parsed,
                semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parsed))
        }
        return PL0GrammarRecoveryTrialResult(recovery: recovery, validatedTree: tree,
            sourceMap: sourceMap,
            parse: cst.map { makeResult(prepared, tree: $0, diagnostics: diagnostics,
                                       recovery: model, nanoseconds: nanoseconds, recovering: true, nativeReuse: nativeReuse) },
            partialAnalysis: partialAnalysis, elapsedNanoseconds: trialNanoseconds(since: start), nativeReuse: nativeReuse)
    }
}

/// Reuse Parser's generic syntax-node value for a located derivation. The ordinal
/// binds native leaves to the shared repaired-source map, checking exact spans
/// and retaining inserted/source provenance. It never predicts a production or
/// advances according to a token's kind.
/// Empty productions anchor at native lookahead, including trivia before it.
private struct TrialSourceMapping {
    let tokens: [PL0Token]
    let kinds: [PL0TokenKind]
    let source: String
    let sourceMap: ParseRecoverySourceMap
    var ordinal = 0

    private enum Task {
        case strict(ParseTree)
        case annotated(LLRecoverySyntaxTree)
        case reduce(name: String, count: Int, first: Int)
    }

    mutating func located(_ tree: ParseTree) throws -> SyntaxNode {
        try located(.strict(tree))
    }

    /// A typed hole consumes no input. Both entry points use the same iterative
    /// emitter so right-recursive grammar lists do not consume the worker stack.
    mutating func located(_ tree: LLRecoverySyntaxTree) throws -> SyntaxNode {
        try located(.annotated(tree))
    }

    private mutating func located(_ root: Task) throws -> SyntaxNode {
        var pending = [root]
        var results: [SyntaxNode] = []
        while let task = pending.popLast() {
            switch task {
            case .strict(.leaf(let range)):
                let extent = NSRange(range, in: source)
                guard sourceMap.tokens.indices.contains(ordinal), kinds.indices.contains(ordinal),
                      sourceMap.tokens[ordinal].range == SourceRange(location: extent.location, length: extent.length) else {
                    throw PL0GrammarCSTTrialError.sourceLeafMismatch(ordinal)
                }
                let mapped = sourceMap.tokens[ordinal]
                let kind = kinds[ordinal]
                ordinal += 1
                results.append(SyntaxNode(kind: kind.grammarName, range: mapped.range,
                    origin: mapped.originalTokenIndex == nil ? .recovered : .source))
            case .strict(.node(let rule, let children)):
                pending.append(.reduce(name: rule.name, count: children.count, first: ordinal))
                pending.append(contentsOf: children.reversed().map(Task.strict))
            case .strict(.empty):
                results.append(SyntaxNode(kind: "@empty", range: try span(ordinal, ordinal)))
            case .annotated(.node(let rule, let children)):
                pending.append(.reduce(name: rule.name, count: children.count, first: ordinal))
                pending.append(contentsOf: children.reversed().map(Task.annotated))
            case .annotated(.leaf(.source(let index))):
                guard tokens.indices.contains(index), sourceMap.originalTokenIndex(at: ordinal) == index else {
                    throw PL0GrammarCSTTrialError.sourceLeafMismatch(ordinal)
                }
                let token = tokens[index]
                ordinal += 1
                results.append(SyntaxNode(kind: token.kind.grammarName, range: token.range))
            case .annotated(.leaf(.hole(let rule, let index))):
                guard tokens.indices.contains(index), sourceMap.originalTokenIndex(at: ordinal) == index else {
                    throw PL0GrammarCSTTrialError.sourceLeafMismatch(ordinal)
                }
                results.append(SyntaxNode(kind: rule.name,
                    range: .init(location: tokens[index].range.location, length: 0), origin: .recovered))
            case .annotated(.leaf(.inserted)), .annotated(.empty):
                throw PL0GrammarCSTTrialError.unsupportedProjection(rule: "partial syntax", children: [])
            case .reduce(let name, let count, let first):
                // Reduction happens after its children, retaining their exact
                // source order and the original first/end token extent checks.
                let children = Array(results.suffix(count))
                results.removeLast(count)
                results.append(SyntaxNode(kind: name, range: try span(first, ordinal), children: children))
            }
        }
        guard results.count == 1 else { throw PL0GrammarCSTTrialError.sourceLeafMismatch(ordinal) }
        return results[0]
    }

    private func span(_ first: Int, _ end: Int) throws -> SourceRange {
        // Parser owns empty-production anchors and token-to-source boundaries.
        guard let range = sourceMap.sourceRange(leftExtent: first, rightExtent: end) else {
            throw PL0GrammarCSTTrialError.sourceLeafMismatch(first)
        }
        // Inserted punctuation anchors are display locations, not consumed
        // source. Trim them from semantic node ends, preserving empty-production
        // lookahead anchors. This is the existing canonical CST span convention.
        if let original = sourceMap.originalTokenExtent(leftExtent: first, rightExtent: end) {
            return SourceRange(location: range.location,
                length: max(0, tokens[original.upperBound - 1].range.end - range.location))
        }
        return range
    }
}

/// Language-specific role projection, not another PL/0 recognizer. Shape guards
/// intentionally fail closed when a grammar change needs a new semantic mapping.
/// Right-recursive grammar lists flatten into the existing source-ordered CST;
/// Expression/Term remain flat chains so the existing compiler owns left folds.
private struct TrialCSTProjection {
    let recoverySites: [Int: SourceRange]
    init(recoverySites: [Int: SourceRange] = [:]) { self.recoverySites = recoverySites }

    func project(_ node: SyntaxNode) throws -> SyntaxNode {
        switch node.kind {
        case "Program":
            let fields = try parts(node, ["Block", "PERIOD"])
            return make("Program", node, [try project(fields[0])])
        case "Block":
            let fields = try parts(node, ["ConstPart", "VarPart", "Procedures", "Statement"])
            var children: [SyntaxNode] = []
            for declaration in fields.prefix(2) where !declaration.children.isEmpty { children.append(try project(declaration)) }
            children += try procedures(fields[2])
            children.append(try project(fields[3]))
            return make("Block", node, children)
        case "ConstPart":
            let fields = try parts(node, ["CONST", "ConstDefinition", "MoreConsts", "SEMICOLON"])
            let definitions = [try project(fields[1])] + (try list(fields[2], separator: "COMMA",
                item: "ConstDefinition", transform: project))
            return make("ConstDeclaration", node, definitions)
        case "ConstDefinition":
            let fields = try parts(node, ["ConstantName", "EQUAL", "NUMBER"])
            return make("ConstDefinition", node, [try project(fields[0]), make("Number", fields[2])]
                .filter { $0.origin == .source || $0.kind == "MissingConstantName" })
        case "ConstantName":
            // A hole preserves the declaration slot, but is deliberately not a
            // DeclarationName: the semantic visitor must not register a symbol.
            if node.origin == .recovered && node.children.isEmpty {
                return make("MissingConstantName", node)
            }
            let fields = try parts(node, ["IDENTIFIER"])
            return make("DeclarationName", fields[0])
        case "VarPart":
            let fields = try parts(node, ["VAR", "IDENTIFIER", "MoreVars", "SEMICOLON"])
            let names = [make("DeclarationName", fields[1])] + (try list(fields[2], separator: "COMMA",
                item: "IDENTIFIER", transform: { make("DeclarationName", $0) }))
            return make("VarDeclaration", node, names.filter { $0.origin == .source })
        case "Statement":
            let projected = try statement(node)
            guard let skipped = recoverySites[node.range.location] else { return projected }
            if node.children.isEmpty {
                return SyntaxNode(kind: "ErrorStatement", range: skipped, origin: .recovered)
            }
            return SyntaxNode(kind: "RecoveredStatement",
                range: .init(location: skipped.location, length: max(0, projected.range.end - skipped.location)),
                origin: .recovered, children: [projected])
        case "Condition":
            if node.children.first?.kind == "ODD" {
                let fields = try parts(node, ["ODD", "Expression"])
                return make("OddCondition", node, [try project(fields[1])])
            }
            let fields = try parts(node, ["Expression", "Relation", "Expression"])
            if fields[1].origin == .recovered && fields[1].children.isEmpty {
                if fields[2].origin == .recovered && fields[2].children.isEmpty {
                    // The source does not establish odd versus a comparison.
                    // Retain the authored value without claiming either form.
                    return make("IncompleteCondition", node, [try project(fields[0]),
                        make("MissingConditionTail", fields[1])])
                }
                return make("Comparison", node, [try project(fields[0]),
                    make("MissingRelation", fields[1]), try project(fields[2])])
            }
            guard fields[1].children.count == 1,
                  ["EQUAL", "NE", "LT", "LE", "GT", "GE"].contains(fields[1].children[0].kind) else {
                throw unsupported(fields[1])
            }
            return make("Comparison", node, [try project(fields[0]),
                make("RelationOperator", fields[1].children[0]), try project(fields[2])])
        case "AssignmentTarget":
            if node.origin == .recovered && node.children.isEmpty {
                return make("MissingAssignmentTarget", node)
            }
            // A grammar-owned name projects to the existing canonical leaf;
            // valid consumers do not acquire an extra wrapper node.
            let fields = try parts(node, ["IDENTIFIER"])
            return make("AssignmentTarget", fields[0])
        case "Expression":
            if node.origin == .recovered && node.children.isEmpty {
                return make("MissingExpression", node)
            }
            let fields = try parts(node, ["Sign", "Term", "MoreTerms"])
            var children: [SyntaxNode] = []
            if !fields[0].children.isEmpty {
                guard fields[0].children.count == 1, ["PLUS", "MINUS"].contains(fields[0].children[0].kind) else { throw unsupported(fields[0]) }
                children.append(make("UnaryOperator", fields[0].children[0]))
            }
            children.append(try project(fields[1]))
            children += try chain(fields[2], item: "Term", operators: ["PLUS", "MINUS"])
            return make("Expression", node, children)
        case "Term":
            if node.origin == .recovered && node.children.isEmpty {
                return make("MissingTerm", node)
            }
            let fields = try parts(node, ["Factor", "MoreFactors"])
            let factors = [try project(fields[0])] + (try chain(fields[1], item: "Factor", operators: ["STAR", "SLASH"]))
            return make("Term", node, factors)
        case "Factor":
            if node.origin == .recovered && node.children.isEmpty {
                return make("MissingFactor", node)
            }
            if node.children.count == 1, let leaf = node.children.first {
                if leaf.kind == "IDENTIFIER" { return make("Identifier", leaf) }
                if leaf.kind == "NUMBER" { return make("Number", leaf) }
            }
            let fields = try parts(node, ["LPAREN", "Expression", "RPAREN"])
            return make("ParenthesizedExpression", node, [try project(fields[1])])
        default: throw unsupported(node)
        }
    }

    private func statement(_ node: SyntaxNode) throws -> SyntaxNode {
        switch node.children.first?.kind {
        case nil: return make("EmptyStatement", node)
        case "AssignmentTarget":
            let fields = try parts(node, ["AssignmentTarget", "ASSIGN", "Expression"])
            return make("Assignment", node, [try project(fields[0]), try project(fields[2])])
        case "CALL":
            let fields = try parts(node, ["CALL", "IDENTIFIER"])
            return make("Call", node, [make("ProcedureReference", fields[1])].filter { $0.origin == .source })
        case "BEGIN":
            let fields = try parts(node, ["BEGIN", "Statement", "MoreStatements", "END"])
            // Reference CST omits the implicit empty first statement in begin/end,
            // but retains authored empty slots around semicolons, including the last.
            let omitEmpty = fields[1].children.isEmpty && fields[2].children.isEmpty
                && recoverySites[fields[1].range.location] == nil
            let first = omitEmpty ? [] : [try project(fields[1])]
            let rest = try list(fields[2], separator: "SEMICOLON", item: "Statement", transform: project)
            return make("BeginStatement", node, first + rest)
        case "IF", "WHILE":
            let isIf = node.children.first?.kind == "IF"
            let fields = try parts(node, [isIf ? "IF" : "WHILE", "Condition", isIf ? "THEN" : "DO", "Statement"])
            return make(isIf ? "IfStatement" : "WhileStatement", node, [try project(fields[1]), try project(fields[3])])
        default: throw unsupported(node)
        }
    }

    private func procedures(_ node: SyntaxNode) throws -> [SyntaxNode] {
        var tail = node
        var result: [SyntaxNode] = []
        while !tail.children.isEmpty {
            let fields = try parts(tail, ["PROCEDURE", "IDENTIFIER", "SEMICOLON", "Block", "SEMICOLON", "Procedures"])
            // A missing closing semicolon anchors at lookahead, potentially
            // beyond trivia. It contributes no consumed source to this body.
            let sourceEnd = fields[4].origin == .source ? fields[4].range.end
                : fields.prefix(4).filter { $0.origin == .source && $0.range.length > 0 }
                    .map(\.range.end).max() ?? fields[0].range.location
            let names = [make("DeclarationName", fields[1])].filter { $0.origin == .source }
            result.append(SyntaxNode(kind: "ProcedureDeclaration",
                range: .init(location: fields[0].range.location, length: sourceEnd - fields[0].range.location),
                children: names + [try project(fields[3])]))
            tail = fields[5]
        }
        return result
    }

    private func list(_ node: SyntaxNode, separator: String, item: String,
                      transform: (SyntaxNode) throws -> SyntaxNode) throws -> [SyntaxNode] {
        var tail = node
        var result: [SyntaxNode] = []
        while !tail.children.isEmpty {
            let fields = try parts(tail, [separator, item, node.kind])
            result.append(try transform(fields[1]))
            tail = fields[2]
        }
        return result
    }

    private func chain(_ node: SyntaxNode, item: String, operators: Set<String>) throws -> [SyntaxNode] {
        var tail = node
        var result: [SyntaxNode] = []
        while !tail.children.isEmpty {
            guard tail.children.count == 3, operators.contains(tail.children[0].kind) else { throw unsupported(tail) }
            let fields = try parts(tail, [tail.children[0].kind, item, node.kind])
            result += [make("BinaryOperator", fields[0]), try project(fields[1])]
            tail = fields[2]
        }
        return result
    }

    private func parts(_ node: SyntaxNode, _ kinds: [String]) throws -> [SyntaxNode] {
        guard node.children.map(\.kind) == kinds else { throw unsupported(node) }
        return node.children
    }
    private func make(_ kind: String, _ source: SyntaxNode, _ children: [SyntaxNode] = []) -> SyntaxNode {
        SyntaxNode(kind: kind, range: source.range, origin: source.origin, children: children)
    }
    private func unsupported(_ node: SyntaxNode) -> PL0GrammarCSTTrialError {
        .unsupportedProjection(rule: node.kind, children: node.children.map(\.kind))
    }
}

/// Parser metrics stop before semantic analysis; the overall trial also includes
/// partial semantic construction when requested. Keep the conversion in one place.
private func trialNanoseconds(since start: ContinuousClock.Instant) -> UInt64 {
    let duration = start.duration(to: .now).components
    return UInt64(max(0, duration.seconds)) * 1_000_000_000
        + UInt64(max(0, duration.attoseconds) / 1_000_000_000)
}

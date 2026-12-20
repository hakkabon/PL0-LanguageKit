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

    public var description: String {
        switch self {
        case .lexicalFailure: "The grammar CST trial requires lexically valid input."
        case .recognitionRejected(let detail): "Native LL recognition rejected input: \(detail)"
        case .unsupportedProjection(let rule, let children):
            "Unsupported CST projection for \(rule): \(children.joined(separator: ", "))"
        case .sourceLeafMismatch(let index): "Native tree leaf does not match source token \(index)."
        }
    }
}

/// Valid-input experiment, separate from the production editing parser. Native
/// LL recognition consumes the compiled grammar; this adapter assigns semantic
/// CST roles to its proven derivation. It performs no recovery or state reuse.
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
                          eofCompletionTerminals: Set(finite))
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
        var source = TrialSourceMapping(tokens: stream.tokens, source: stream.source, sourceMap: sourceMap)
        let derivation = try source.located(native)
        guard source.ordinal == stream.count else { throw PL0GrammarCSTTrialError.sourceLeafMismatch(source.ordinal) }
        let root = try TrialCSTProjection().project(derivation)
        let tree = ConcreteSyntaxTree(root: root, sourceTokens: prepared.lexed.tokens)
        let duration = start.duration(to: .now).components
        let nanoseconds = UInt64(max(0, duration.seconds)) &* 1_000_000_000
            &+ UInt64(max(0, duration.attoseconds) / 1_000_000_000)
        return PL0ParseResult(version: prepared.sourceSnapshot.revision.rawValue,
            parser: .init(id: "grammar-ll-cst-trial", displayName: "Grammar LL CST trial",
                          capabilities: [.deterministicTree]),
            grammarArtifact: languageKit.artifact.grammarIdentity,
            tokens: prepared.lexed.tokens, losslessTokens: prepared.lexed.losslessTokens,
            syntaxTree: tree, diagnostics: [],
            recovery: .init(actions: [], expectations: [], diagnostics: []),
            metrics: .init(sourceLength: prepared.sourceSnapshot.utf16Count, tokenCount: stream.count,
                lexingNanoseconds: prepared.lexingNanoseconds, parsingNanoseconds: nanoseconds,
                recoveryCount: 0, incrementalLexing: prepared.lexMetrics,
                incrementalParsing: .init(reusedNodeCount: 0, reusedTokenCount: 0,
                                          parsedNodeCount: root.nodeCount, incremental: false)))
    }
}

/// Recovery evidence deliberately exposes native syntax with its source map,
/// rather than forcing partial productions into the legacy semantic CST roles.
/// `validatedTree` exists only when the complete repaired stream parses strictly.
/// Inserted terminals have no authored identity in `sourceMap`.
public struct PL0GrammarRecoveryTrialResult {
    public let recovery: LLParseResult
    public let validatedTree: ParseTree?
    public let sourceMap: ParseRecoverySourceMap
    public let elapsedNanoseconds: UInt64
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
        let recovery = parser.parseWithRecovery(stream: stream)
        let replay = try LLRecoveryReplay(stream: stream, edits: recovery.recoveryEdits)
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: stream.tokens.map(\.range),
            endOfInputOffset: stream.source.utf16.count, edits: replay.edits)
        // Panic recovery can abandon nonterminals. Its nominal 'recovered'
        // status alone must never certify that the proposed edits fix the input.
        let tree = try? parser.parse(stream: replay)
        let duration = start.duration(to: .now).components
        return PL0GrammarRecoveryTrialResult(recovery: recovery, validatedTree: tree,
            sourceMap: sourceMap, elapsedNanoseconds:
                UInt64(max(0, duration.seconds)) * 1_000_000_000
                    + UInt64(max(0, duration.attoseconds) / 1_000_000_000))
    }
}

/// Reuse Parser's generic syntax-node value for a located derivation. The ordinal
/// only binds native leaves to original lexer tokens, checking their exact spans;
/// it never predicts a production or advances according to a token's kind.
/// Empty productions anchor at native lookahead, including trivia before it.
private struct TrialSourceMapping {
    let tokens: [PL0Token]
    let source: String
    let sourceMap: ParseRecoverySourceMap
    var ordinal = 0

    mutating func located(_ tree: ParseTree) throws -> SyntaxNode {
        let first = ordinal
        switch tree {
        case .leaf(let range):
            let span = NSRange(range, in: source)
            guard tokens.indices.contains(ordinal), tokens[ordinal].range.location == span.location,
                  tokens[ordinal].range.length == span.length else {
                throw PL0GrammarCSTTrialError.sourceLeafMismatch(ordinal)
            }
            let token = tokens[ordinal]
            ordinal += 1
            return SyntaxNode(kind: token.kind.grammarName, range: token.range)
        case .node(let rule, let children):
            let located = try children.map { try self.located($0) }
            return SyntaxNode(kind: rule.name, range: try span(first, ordinal), children: located)
        case .empty:
            return SyntaxNode(kind: "@empty", range: try span(first, first))
        }
    }

    private func span(_ first: Int, _ end: Int) throws -> SourceRange {
        // Parser owns empty-production anchors and token-to-source boundaries.
        guard let range = sourceMap.sourceRange(leftExtent: first, rightExtent: end) else {
            throw PL0GrammarCSTTrialError.sourceLeafMismatch(first)
        }
        return range
    }
}

/// Language-specific role projection, not another PL/0 recognizer. Shape guards
/// intentionally fail closed when a grammar change needs a new semantic mapping.
/// Right-recursive grammar lists flatten into the existing source-ordered CST;
/// Expression/Term remain flat chains so the existing compiler owns left folds.
private struct TrialCSTProjection {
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
            let fields = try parts(node, ["IDENTIFIER", "EQUAL", "NUMBER"])
            return make("ConstDefinition", node, [make("DeclarationName", fields[0]), make("Number", fields[2])])
        case "VarPart":
            let fields = try parts(node, ["VAR", "IDENTIFIER", "MoreVars", "SEMICOLON"])
            let names = [make("DeclarationName", fields[1])] + (try list(fields[2], separator: "COMMA",
                item: "IDENTIFIER", transform: { make("DeclarationName", $0) }))
            return make("VarDeclaration", node, names)
        case "Statement": return try statement(node)
        case "Condition":
            if node.children.first?.kind == "ODD" {
                let fields = try parts(node, ["ODD", "Expression"])
                return make("OddCondition", node, [try project(fields[1])])
            }
            let fields = try parts(node, ["Expression", "Relation", "Expression"])
            guard fields[1].children.count == 1,
                  ["EQUAL", "NE", "LT", "LE", "GT", "GE"].contains(fields[1].children[0].kind) else {
                throw unsupported(fields[1])
            }
            return make("Comparison", node, [try project(fields[0]),
                make("RelationOperator", fields[1].children[0]), try project(fields[2])])
        case "Expression":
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
            let fields = try parts(node, ["Factor", "MoreFactors"])
            let factors = [try project(fields[0])] + (try chain(fields[1], item: "Factor", operators: ["STAR", "SLASH"]))
            return make("Term", node, factors)
        case "Factor":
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
        case "IDENTIFIER":
            let fields = try parts(node, ["IDENTIFIER", "ASSIGN", "Expression"])
            return make("Assignment", node, [make("AssignmentTarget", fields[0]), try project(fields[2])])
        case "CALL":
            let fields = try parts(node, ["CALL", "IDENTIFIER"])
            return make("Call", node, [make("ProcedureReference", fields[1])])
        case "BEGIN":
            let fields = try parts(node, ["BEGIN", "Statement", "MoreStatements", "END"])
            // Reference CST omits the implicit empty first statement in begin/end,
            // but retains authored empty slots around semicolons, including the last.
            let first = fields[1].children.isEmpty && fields[2].children.isEmpty ? [] : [try project(fields[1])]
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
            result.append(SyntaxNode(kind: "ProcedureDeclaration",
                range: .init(location: fields[0].range.location,
                             length: fields[4].range.end - fields[0].range.location),
                children: [make("DeclarationName", fields[1]), try project(fields[3])]))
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
        SyntaxNode(kind: kind, range: source.range, children: children)
    }
    private func unsupported(_ node: SyntaxNode) -> PL0GrammarCSTTrialError {
        .unsupportedProjection(rule: node.kind, children: node.children.map(\.kind))
    }
}

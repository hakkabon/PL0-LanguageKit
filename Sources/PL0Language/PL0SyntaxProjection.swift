import Foundation
import Grammar
import LL_Parsing
import Parser

/// Reuse Parser's generic syntax-node value for a located derivation. The ordinal
/// binds native leaves to the shared repaired-source map, checking exact spans
/// and retaining inserted/source provenance. It never predicts a production or
/// advances according to a token's kind.
/// Empty productions anchor at native lookahead, including trivia before it.
struct PL0SourceMapping {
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
                    throw PL0GrammarParserError.sourceLeafMismatch(ordinal)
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
                    throw PL0GrammarParserError.sourceLeafMismatch(ordinal)
                }
                let token = tokens[index]
                ordinal += 1
                results.append(SyntaxNode(kind: token.kind.grammarName, range: token.range))
            case .annotated(.leaf(.hole(let rule, let index))):
                guard tokens.indices.contains(index), sourceMap.originalTokenIndex(at: ordinal) == index else {
                    throw PL0GrammarParserError.sourceLeafMismatch(ordinal)
                }
                results.append(SyntaxNode(kind: rule.name,
                    range: .init(location: tokens[index].range.location, length: 0), origin: .recovered))
            case .annotated(.leaf(.inserted)), .annotated(.empty):
                throw PL0GrammarParserError.unsupportedProjection(rule: "partial syntax", children: [])
            case .reduce(let name, let count, let first):
                // Reduction happens after its children, retaining their exact
                // source order and the original first/end token extent checks.
                let children = Array(results.suffix(count))
                results.removeLast(count)
                results.append(SyntaxNode(kind: name, range: try span(first, ordinal), children: children))
            }
        }
        guard results.count == 1 else { throw PL0GrammarParserError.sourceLeafMismatch(ordinal) }
        return results[0]
    }

    private func span(_ first: Int, _ end: Int) throws -> SourceRange {
        // Parser owns empty-production anchors and token-to-source boundaries.
        guard let range = sourceMap.sourceRange(leftExtent: first, rightExtent: end) else {
            throw PL0GrammarParserError.sourceLeafMismatch(first)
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
struct PL0CSTProjection {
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
    private func unsupported(_ node: SyntaxNode) -> PL0GrammarParserError {
        .unsupportedProjection(rule: node.kind, children: node.children.map(\.kind))
    }
}

/// Parser metrics stop before semantic analysis; the overall trial also includes
/// partial semantic construction when requested. Keep the conversion in one place.

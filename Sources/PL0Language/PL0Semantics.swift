import Foundation
import IncrementalParsing
import LanguageExperimentProtocol
import LanguageTooling

public enum PL0SymbolKind: String, Sendable, Equatable, Codable {
    case constant, variable, procedure
}

public struct PL0Symbol: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let kind: PL0SymbolKind
    public let declarationRange: SourceRange
    public let scopeID: Int
    public let lexicalLevel: Int
    public let slot: Int?
    public let constantValue: Int?
}

public struct PL0SymbolReference: Sendable, Equatable, Identifiable {
    public let range: SourceRange
    public let symbolID: String
    public var id: String { "\(range.location):\(range.length):\(symbolID)" }
}

public struct PL0SemanticScope: Sendable, Equatable, Identifiable {
    public let id: Int
    public let parentID: Int?
    public let range: SourceRange
    public let symbolIDs: [String]
}

public enum PL0SemanticClassification: Sendable, Equatable {
    case keyword
    case number
    case operatorToken
    case symbol(PL0SymbolKind)
}

public struct PL0SemanticToken: Sendable, Equatable, Identifiable {
    public let range: SourceRange
    public let classification: PL0SemanticClassification
    public let isDeclaration: Bool
    public var id: String { "\(range.location):\(range.length):\(isDeclaration)" }
}

public struct PL0SemanticReuseMetrics: Sendable, Equatable {
    public let incremental: Bool
    public let baseVersion: UInt64?
    public let reusedSymbolCount: Int
    public let rebuiltSymbolCount: Int
    public let reusedReferenceCount: Int
    public let rebuiltReferenceCount: Int
    public let dependencyInvalidationCount: Int

    public static let full = PL0SemanticReuseMetrics(
        incremental: false, baseVersion: nil,
        reusedSymbolCount: 0, rebuiltSymbolCount: 0,
        reusedReferenceCount: 0, rebuiltReferenceCount: 0,
        dependencyInvalidationCount: 0)
}

/// Semantic evidence projected from parser-owned syntax for one exact document.
/// Symbol IDs come from stable lexer token IDs, so unchanged declarations keep
/// their identity across incremental edits.
public struct PL0SemanticModel: Sendable {
    public let revision: IncrementalParsing.SourceRevision
    public var version: UInt64 { revision.rawValue }
    public let grammarFingerprint: String
    public let symbols: [PL0Symbol]
    public let references: [PL0SymbolReference]
    public let scopes: [PL0SemanticScope]
    let bindingHighlights: [PL0SemanticToken]
    // Keep the original token array for callers of the mixed compatibility view.
    // The provider uses authored lexical elements and binding highlights directly.
    private let compatibilityTokens: [PL0Token]

    public var semanticTokens: [PL0SemanticToken] {
        let lexicalHighlights = compatibilityTokens.compactMap { token -> PL0SemanticToken? in
            guard let classification = token.kind.lexicalSemanticClassification else { return nil }
            return PL0SemanticToken(range: token.range, classification: classification,
                                    isDeclaration: false)
        }
        return (bindingHighlights + lexicalHighlights).sorted { $0.range.location < $1.range.location }
    }
    public let diagnostics: [ParseDiagnostic]
    public let reuseMetrics: PL0SemanticReuseMetrics

    /// Immutable projection built once with this model, shared by navigation,
    /// completion, rename and LSP queries. No lazy mutation crosses actor boundaries.
    public let toolingIndex: ToolingSemanticIndex
    // Retain PL/0-only compiler facts without rebuilding them from display detail.
    private let symbolsByID: [String: PL0Symbol]

    init(revision: SourceRevision, grammarFingerprint: String, symbols: [PL0Symbol],
         references: [PL0SymbolReference], scopes: [PL0SemanticScope],
         bindingHighlights: [PL0SemanticToken], compatibilityTokens: [PL0Token],
         diagnostics: [ParseDiagnostic],
         reuseMetrics: PL0SemanticReuseMetrics) {
        self.revision = revision
        self.grammarFingerprint = grammarFingerprint
        self.symbols = symbols
        self.references = references
        self.scopes = scopes
        self.bindingHighlights = bindingHighlights
        self.compatibilityTokens = compatibilityTokens
        self.diagnostics = diagnostics
        self.reuseMetrics = reuseMetrics
        symbolsByID = Dictionary(uniqueKeysWithValues: symbols.map { ($0.id, $0) })
        toolingIndex = ToolingSemanticIndex(
            symbols: symbols.map { symbol in
                ToolingSymbol(
                    id: .init(symbol.id),
                    name: symbol.name,
                    kind: symbol.kind.toolingKind,
                    declarationRange: symbol.declarationRange.incrementalRange,
                    scopeID: .init(String(symbol.scopeID)),
                    detail: symbol.toolingDetail,
                    modifiers: ["declaration"])
            },
            references: references.map {
                ToolingReference(
                    symbolID: .init($0.symbolID),
                    range: $0.range.incrementalRange)
            },
            scopes: scopes.map {
                ToolingScope(
                    id: .init(String($0.id)),
                    parentID: $0.parentID.map { .init(String($0)) },
                    range: $0.range.incrementalRange,
                    symbolIDs: $0.symbolIDs.map { ToolingSymbolID($0) })
            })
    }

    public func symbol(id: String) -> PL0Symbol? {
        symbolsByID[id]
    }

    public func declaration(referencedAt offset: Int) -> PL0Symbol? {
        // This compatibility API intentionally excludes declaration sites.
        guard let reference = toolingIndex.reference(at: offset) else { return nil }
        return symbol(id: reference.symbolID.rawValue)
    }

    public func visibleSymbols(at offset: Int) -> [PL0Symbol] {
        toolingIndex.visibleSymbols(at: offset).compactMap { symbol(id: $0.id.rawValue) }
    }

}

private extension PL0SymbolKind {
    var toolingKind: ToolingSymbolKind {
        switch self {
        case .constant: .constant
        case .variable: .variable
        case .procedure: .function
        }
    }
}

private extension PL0Symbol {
    var toolingDetail: String {
        var result = "\(kind.rawValue) \(name)"
        if let constantValue { result += " = \(constantValue)" }
        if let slot { result += " · level \(lexicalLevel), slot \(slot)" }
        return result
    }
}

public struct PL0Analysis: Sendable {
    public let prepared: PL0PreparedFrontend
    public let parse: ParseResult
    public let semantics: PL0SemanticModel
    public init(prepared: PL0PreparedFrontend, parse: ParseResult, semantics: PL0SemanticModel) {
        self.prepared = prepared
        self.parse = parse
        self.semantics = semantics
    }

}

public struct PL0SemanticAnalyzer: Sendable {
    public init() {}

    public func analyze(_ prepared: PL0PreparedFrontend,
                        parse: ParseResult) -> PL0SemanticModel {
        precondition(parse.revision == prepared.sourceSnapshot.revision,
                     "Semantic input and parse revisions differ")
        precondition(parse.grammarArtifact.fingerprint == prepared.grammarFingerprint,
                     "Semantic input and parse grammars differ")
        return Analyzer(prepared: prepared, parse: parse, previous: nil).build().model
    }
}

/// Retains declaration signatures and resolved reference bindings for one
/// document. A binding is reusable only when both its token identity and the
/// declaration chain capable of resolving its spelling are unchanged.
public struct PL0IncrementalSemanticAnalyzer: Sendable {
    private var previous: SemanticCache?

    public init() {}

    public mutating func analyze(
        _ prepared: PL0PreparedFrontend, parse: ParseResult
    ) -> PL0SemanticModel {
        precondition(parse.revision == prepared.sourceSnapshot.revision,
                     "Semantic input and parse revisions differ")
        precondition(parse.grammarArtifact.fingerprint == prepared.grammarFingerprint,
                     "Semantic input and parse grammars differ")
        let reusable = prepared.lexMetrics.incremental
            && previous?.grammarFingerprint == prepared.grammarFingerprint
            ? previous : nil
        let result = Analyzer(prepared: prepared, parse: parse, previous: reusable).build()
        previous = result.cache
        return result.model
    }

    public mutating func reset() { previous = nil }
}

private struct DeclarationSignature: Sendable, Equatable {
    let name: String
    let kind: PL0SymbolKind
    let scopeKey: String
    let lexicalLevel: Int
    let slot: Int?
    let constantValue: Int?
}

private struct BindingCache: Sendable {
    let environmentFingerprint: String
    let context: String
    let symbolID: String?
    let diagnostic: String?
}

private struct SemanticCache: Sendable {
    let revision: SourceRevision
    let grammarFingerprint: String
    var declarations: [String: DeclarationSignature]
    var bindings: [String: BindingCache]
}

private final class Analyzer {
    private struct Scope {
        let id: Int
        let key: String
        let parentID: Int?
        let level: Int
        let start: Int
        var end: Int
        var symbols: [String: String] = [:]
        var symbolIDs: [String] = []
        var nextVariableSlot = 0
    }

    private let prepared: PL0PreparedFrontend
    private let previous: SemanticCache?
    private let tokens: [PL0Token]
    private let root: SyntaxNode
    private let syntaxAvailability: PL0SyntaxAvailability
    private let sourceTokens: [SourceRange: PL0Token]
    private let followingOffsets: [Int: Int]
    private var symbols: [String: PL0Symbol] = [:]
    private var references: [PL0SymbolReference] = []
    private var scopes: [Scope] = []
    private var scopeStack: [Int] = []
    private var diagnostics: [ParseDiagnostic] = []
    private var nextCache: SemanticCache
    private var reusedSymbolCount = 0
    private var reusedReferenceCount = 0
    private var dependencyInvalidationCount = 0
    private var referenceSiteCount = 0

    init(prepared: PL0PreparedFrontend, parse: ParseResult, previous: SemanticCache?) {
        self.prepared = prepared
        self.previous = previous
        tokens = prepared.input.tokens
        root = parse.root
        syntaxAvailability = parse.syntaxAvailability
        // CST spans end at the last consumed token. Extend scope coverage
        // through following trivia so a caret before the next token/EOF is
        // still inside its scope. This is coordinate mapping, not recognition.
        followingOffsets = Dictionary(uniqueKeysWithValues:
            zip(tokens, tokens.dropFirst()).map { ($0.range.end, $1.range.location) })
        // Only authored, parser-retained terminals can introduce bindings.
        // Synthetic repairs and skipped tokens never become declarations.
        let retained = Set(parse.syntaxTree.terminals.filter { $0.disposition == .source }.map(\.id))
        sourceTokens = Dictionary(uniqueKeysWithValues: tokens.filter { retained.contains($0.id) }.map { ($0.range, $0) })
        nextCache = SemanticCache(revision: prepared.sourceSnapshot.revision,
                                  grammarFingerprint: prepared.grammarFingerprint,
                                  declarations: [:], bindings: [:])
    }


    func build() -> (model: PL0SemanticModel, cache: SemanticCache) {
        guard syntaxAvailability != .diagnosticsOnly, !tokens.isEmpty else { return (emptyModel(), nextCache) }
        visit(root)
        // Highlighting is a projection of finalized bindings, not a second
        // mutable output of each declaration/cache-hit/cache-miss branch.
        // Unresolved uses and rejected duplicate declarations have no binding;
        // wrong-kind uses retain the resolved symbol's actual classification.
        let bindingHighlights = symbols.values.map {
            PL0SemanticToken(range: $0.declarationRange,
                classification: .symbol($0.kind), isDeclaration: true)
        } + references.compactMap { reference in
            symbols[reference.symbolID].map {
                PL0SemanticToken(range: reference.range,
                    classification: .symbol($0.kind), isDeclaration: false)
            }
        }
        let model = PL0SemanticModel(
            revision: prepared.sourceSnapshot.revision,
            grammarFingerprint: prepared.grammarFingerprint,
            symbols: symbols.values.sorted {
                $0.declarationRange.location < $1.declarationRange.location
            }, references: references,
            scopes: scopes.map {
                PL0SemanticScope(
                    id: $0.id, parentID: $0.parentID,
                    range: SourceRange(location: $0.start,
                                       length: max(0, $0.end - $0.start)),
                    symbolIDs: $0.symbolIDs)
            }, bindingHighlights: bindingHighlights, compatibilityTokens: tokens,
            diagnostics: diagnostics,
            reuseMetrics: PL0SemanticReuseMetrics(
                incremental: previous != nil,
                baseVersion: previous?.revision.rawValue,
                reusedSymbolCount: reusedSymbolCount,
                rebuiltSymbolCount: max(0, symbols.count - reusedSymbolCount),
                reusedReferenceCount: reusedReferenceCount,
                rebuiltReferenceCount: max(0, referenceSiteCount - reusedReferenceCount),
                dependencyInvalidationCount: dependencyInvalidationCount))
        return (model, nextCache)
    }

    private func emptyModel() -> PL0SemanticModel {
        PL0SemanticModel(revision: prepared.sourceSnapshot.revision,
                         grammarFingerprint: prepared.grammarFingerprint,
                         symbols: [], references: [], scopes: [],
                         bindingHighlights: [], compatibilityTokens: [], diagnostics: [],
                         reuseMetrics: previous == nil ? .full : PL0SemanticReuseMetrics(
                            incremental: true, baseVersion: previous?.revision.rawValue,
                            reusedSymbolCount: 0, rebuiltSymbolCount: 0,
                            reusedReferenceCount: 0, rebuiltReferenceCount: 0,
                            dependencyInvalidationCount: 0))
    }

    /// Syntax supplies ownership and nesting; this visitor never recognizes
    /// statements from token order or tries to repair the grammar itself.
    private func visit(_ node: SyntaxNode) {
        switch node.kind {
        case "Block":
            visitBlock(node, scopeKey: scopeStack.isEmpty ? "root" : "block:\(node.id)")
        case "ConstDefinition":
            if let name = node.children.first(where: { $0.kind == "DeclarationName" }),
               let token = sourceTokens[name.range] {
                let value = node.children.first(where: { $0.kind == "Number" })
                    .flatMap { sourceTokens[$0.range] }.flatMap { Int($0.lexeme) }
                declare(token, kind: .constant, constantValue: value)
            }
            for child in node.children where child.kind == "Number" { visit(child) }
        case "VarDeclaration":
            for name in node.children where name.kind == "DeclarationName" {
                if let token = sourceTokens[name.range] { declare(token, kind: .variable) }
            }
        case "ProcedureDeclaration":
            let name = node.children.first(where: { $0.kind == "DeclarationName" })
                .flatMap { sourceTokens[$0.range] }
            if let name { declare(name, kind: .procedure) }
            // Declare before entering the body, preserving recursion, lexical
            // levels, sequential sibling visibility and stable scope keys.
            if let body = node.children.first(where: { $0.kind == "Block" }) {
                visitBlock(body, scopeKey: name?.id ?? "missing-procedure:\(node.id)")
            }
        case "AssignmentTarget", "ProcedureReference", "Identifier":
            guard let token = sourceTokens[node.range], token.kind == .identifier else { return }
            if node.kind == "AssignmentTarget" { reference(token, required: .variable) }
            else if node.kind == "ProcedureReference" { reference(token, required: .procedure) }
            else { reference(token, valueContext: true) }
        case "Number":
            if let token = sourceTokens[node.range] { validateInteger(token) }
        default:
            for child in node.children { visit(child) }
        }
    }

    private func visitBlock(_ node: SyntaxNode, scopeKey: String) {
        let parent = scopeStack.last
        let scopeID = scopes.count
        scopes.append(Scope(id: scopeID, key: scopeKey, parentID: parent,
            level: parent.map { scopes[$0].level + 1 } ?? 0,
            start: node.range.location, end: followingOffsets[node.range.end] ?? node.range.end))
        scopeStack.append(scopeID)
        for child in node.children { visit(child) }
        scopeStack.removeLast()
    }

    private func declare(_ token: PL0Token, kind: PL0SymbolKind,
                         constantValue: Int? = nil) {
        guard let scopeID = scopeStack.last else { return }
        let key = token.lexeme.lowercased()
        guard scopes[scopeID].symbols[key] == nil else {
            diagnose("Duplicate declaration of '\(token.lexeme)'", at: token.range)
            return
        }
        let slot: Int?
        if kind == .variable {
            slot = scopes[scopeID].nextVariableSlot
            scopes[scopeID].nextVariableSlot += 1
        } else {
            slot = nil
        }
        let signature = DeclarationSignature(
            name: token.lexeme.lowercased(), kind: kind,
            scopeKey: scopes[scopeID].key,
            lexicalLevel: scopes[scopeID].level,
            slot: slot, constantValue: constantValue)
        if previous?.declarations[token.id] == signature {
            reusedSymbolCount += 1
        } else if previous?.declarations[token.id] != nil {
            dependencyInvalidationCount += 1
        }
        nextCache.declarations[token.id] = signature
        let symbol = PL0Symbol(
            id: token.id, name: token.lexeme, kind: kind,
            declarationRange: token.range, scopeID: scopeID,
            lexicalLevel: scopes[scopeID].level, slot: slot,
            constantValue: constantValue)
        symbols[symbol.id] = symbol
        scopes[scopeID].symbols[key] = symbol.id
        scopes[scopeID].symbolIDs.append(symbol.id)
    }

    private func reference(_ token: PL0Token,
                           required: PL0SymbolKind? = nil,
                           valueContext: Bool = false) {
        referenceSiteCount += 1
        let context = required?.rawValue ?? (valueContext ? "value" : "any")
        let environment = dependencyFingerprint(for: token.lexeme)
        if let cached = previous?.bindings[token.id],
           cached.environmentFingerprint == environment,
           cached.context == context,
           let symbol = cached.symbolID.flatMap({ symbols[$0] }) {
            reusedReferenceCount += 1
            references.append(PL0SymbolReference(
                range: token.range, symbolID: symbol.id))
            if let diagnostic = cached.diagnostic {
                diagnose(diagnostic, at: token.range)
            }
            nextCache.bindings[token.id] = cached
            return
        }
        if let cached = previous?.bindings[token.id],
           cached.environmentFingerprint == environment,
           cached.context == context,
           cached.symbolID == nil {
            reusedReferenceCount += 1
            if let diagnostic = cached.diagnostic {
                diagnose(diagnostic, at: token.range)
            }
            nextCache.bindings[token.id] = cached
            return
        }
        if previous?.bindings[token.id] != nil {
            dependencyInvalidationCount += 1
        }
        guard let symbol = resolve(token.lexeme) else {
            let message = "Unknown identifier '\(token.lexeme)'"
            diagnose(message, at: token.range)
            nextCache.bindings[token.id] = BindingCache(
                environmentFingerprint: environment, context: context,
                symbolID: nil, diagnostic: message)
            return
        }
        let diagnostic: String?
        if let required, symbol.kind != required {
            diagnostic = "'\(token.lexeme)' is not a \(required.rawValue)"
        } else if valueContext, symbol.kind == .procedure {
            diagnostic = "Procedure '\(token.lexeme)' is not a value"
        } else {
            diagnostic = nil
        }
        if let diagnostic {
            diagnose(diagnostic, at: token.range)
        }
        references.append(PL0SymbolReference(
            range: token.range, symbolID: symbol.id))
        nextCache.bindings[token.id] = BindingCache(
            environmentFingerprint: environment, context: context,
            symbolID: symbol.id, diagnostic: diagnostic)
    }

    private func resolve(_ name: String) -> PL0Symbol? {
        let key = name.lowercased()
        for scopeID in scopeStack.reversed() {
            if let id = scopes[scopeID].symbols[key] { return symbols[id] }
        }
        return nil
    }

    /// Only declarations capable of binding this spelling participate. An
    /// unrelated declaration/value edit therefore leaves the cached binding
    /// valid, while inserting a nearer shadow or changing the target's value,
    /// kind, slot, or level invalidates it.
    private func dependencyFingerprint(for name: String) -> String {
        let key = name.lowercased()
        var parts: [String] = []
        for scopeID in scopeStack.reversed() {
            let scope = scopes[scopeID]
            guard let id = scope.symbols[key], let symbol = symbols[id] else {
                parts.append("\(scope.key):-")
                continue
            }
            parts.append([scope.key, symbol.id, symbol.kind.rawValue,
                          String(symbol.lexicalLevel),
                          symbol.slot.map { String($0) } ?? "-",
                          symbol.constantValue.map { String($0) } ?? "-"
                         ].joined(separator: ":"))
            break
        }
        let evidence = parts.joined(separator: "|")
        return StableFingerprint.fnv1a64(evidence)
    }

    private func validateInteger(_ token: PL0Token) {
        if Int(token.lexeme) == nil {
            diagnose("Integer literal is outside the VM range", at: token.range)
        }
    }

    private func diagnose(_ message: String, at range: SourceRange) {
        diagnostics.append(ParseDiagnostic(
            severity: .error, message: message, range: range))
    }

}

// Shared lexical fallback for diagnostics-only provider results. Symbol roles
// still require parser-owned syntax and the semantic index.
extension PL0TokenKind {
    var lexicalSemanticClassification: PL0SemanticClassification? {
        switch self {
        case .const, .varKeyword, .procedure, .call, .begin, .end,
             .ifKeyword, .then, .whileKeyword, .doKeyword, .odd:
            .keyword
        case .number: .number
        case .plus, .minus, .star, .slash, .equal, .notEqual, .less,
             .lessEqual, .greater, .greaterEqual, .assign:
            .operatorToken
        default: nil
        }
    }

}

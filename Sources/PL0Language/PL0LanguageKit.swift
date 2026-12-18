import Foundation
import Grammar
import LanguageExperimentProtocol

public enum PL0LanguageKitError: Error, Sendable, Equatable, CustomStringConvertible {
    case resourceMissing
    case malformedDirective(line: Int, text: String)
    case malformedProduction(String)
    case duplicateToken(String)
    case duplicateOrMissingStart(String)
    case unknownSymbol(production: String, symbol: String)
    case unsupportedToken(String)
    case typedBindingMismatch(missing: [String], unexpected: [String])
    case artifactMismatch(expected: String, actual: String)

    public var description: String {
        switch self {
        case .resourceMissing: "The bundled PL0.grammar resource is missing."
        case let .malformedDirective(line, text): "Malformed grammar directive at line \(line): \(text)"
        case let .malformedProduction(text): "Malformed grammar production: \(text)"
        case let .duplicateToken(name): "Duplicate grammar token \(name)."
        case let .duplicateOrMissingStart(name): "The start symbol '\(name)' is missing or ambiguous."
        case let .unknownSymbol(production, symbol): "Production \(production) refers to unknown symbol \(symbol)."
        case let .unsupportedToken(name): "Token \(name) has no typed PL/0 binding."
        case let .typedBindingMismatch(missing, unexpected):
            "PL/0 typed grammar bindings differ (missing: \(missing), unexpected: \(unexpected))."
        case let .artifactMismatch(expected, actual):
            "Grammar artifact mismatch: expected \(expected), received \(actual)."
        }
    }
}

public struct PL0TokenDefinition: Sendable, Equatable, Hashable {
    public let name: String
    public let pattern: String
    public let kind: PL0TokenKind
}

public enum PL0GrammarSymbolDefinition: Sendable, Equatable, Hashable {
    case terminal(name: String, kind: PL0TokenKind)
    case nonterminal(String)
}

public struct PL0ProductionDefinition: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let lhs: String
    public let rhs: [PL0GrammarSymbolDefinition]
}

public struct PL0GrammarArtifact: Sendable, Equatable {
    public let artifactID: String
    public let revision: UInt64
    public let source: String
    public let fingerprint: String
    public let startSymbol: String
    public let tokenDefinitions: [PL0TokenDefinition]
    public let skipPatterns: [String]
    public let productions: [PL0ProductionDefinition]
    public let lexicalSpecification: LexicalSpecification

    public var grammarIdentity: GrammarArtifactIdentity {
        // Compilation has already validated these values.
        try! .sourceArtifact(id: artifactID, languageID: "pl0",
                             revision: revision, notation: "Workbench",
                             source: source, normalForm: "BNF")
    }

    public func requireFingerprint(_ fingerprint: String) throws {
        guard self.fingerprint == fingerprint else {
            throw PL0LanguageKitError.artifactMismatch(
                expected: self.fingerprint, actual: fingerprint)
        }
    }
}

/// A compiled, immutable PL/0 language definition. The bundled grammar is the
/// single source used for token classification, generated parser productions,
/// Workbench interchange, and experiment identity.
public struct PL0LanguageKit: Sendable, Equatable {
    public static let artifactID = "org.hakkabon.modedit.pl0"

    public static let bundled: PL0LanguageKit = {
        do { return try loadBundled() }
        catch { preconditionFailure("Invalid bundled PL/0 language kit: \(error)") }
    }()

    public let artifact: PL0GrammarArtifact
    let keywordKinds: [String: PL0TokenKind]
    let operatorKinds: [String: PL0TokenKind]

    public var keywordSpellings: [String] { keywordKinds.keys.sorted() }

    public static func loadBundled() throws -> PL0LanguageKit {
        // SwiftPM builds use a command-line resource layout. Installed Apple apps
        // carry package bundles in their resource directory instead.
        let packaged = Bundle.main.resourceURL?.appendingPathComponent("PL0-LanguageKit_PL0Language.bundle")
        let resources = packaged.flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = resources.url(forResource: "PL0", withExtension: "grammar") else {
            throw PL0LanguageKitError.resourceMissing
        }
        return try compile(source: String(contentsOf: url, encoding: .utf8))
    }

    public static func compile(source: String, revision: UInt64 = 1,
                               artifactID: String = artifactID) throws -> PL0LanguageKit {
        let parser = GrammarParser(grammar: source)
        let syntaxTree = parser.parse()
        guard parser.diagnostics.isEmpty else {
            throw PL0LanguageKitError.malformedProduction(
                parser.diagnostics.map(\.description).joined(separator: "; "))
        }
        let specification = parser.lexicalSpecification
        let converter = StandardNotation()
        let converted = converter.rewriteToStandardNotation(syntax: syntaxTree)
        let grammar = Grammar(
            productions: converted.0,
            start: NonTerminal(name: converted.start),
            lexicalTokens: converted.lexical)

        let typedNames = Set(PL0TokenKind.grammarTerminals.map(\.grammarName))
        let declaredNames = Set(specification.significantRules.map(\.name))
        let missing = typedNames.subtracting(declaredNames).sorted()
        let unexpected = declaredNames.subtracting(typedNames).sorted()
        guard missing.isEmpty, unexpected.isEmpty else {
            throw PL0LanguageKitError.typedBindingMismatch(
                missing: missing, unexpected: unexpected)
        }

        let definitions = try specification.significantRules.map { rule -> PL0TokenDefinition in
            guard let kind = PL0TokenKind(grammarName: rule.name) else {
                throw PL0LanguageKitError.unsupportedToken(rule.name)
            }
            return PL0TokenDefinition(
                name: rule.name, pattern: rule.matcher.displaySource, kind: kind)
        }
        let nonterminals = Set(grammar.productions.map { $0.goal.name })
        guard nonterminals.contains(grammar.start.name) else {
            throw PL0LanguageKitError.duplicateOrMissingStart(grammar.start.name)
        }
        var productions: [PL0ProductionDefinition] = []
        for (ordinal, production) in grammar.productions.enumerated() {
            var symbols: [PL0GrammarSymbolDefinition] = []
            for symbol in production.rule {
                switch symbol {
                case .terminal(let terminal):
                    guard let name = grammar.lexicalTokens.first(where: {
                        $0.value == terminal && declaredNames.contains($0.key)
                    })?.key else {
                        throw PL0LanguageKitError.unknownSymbol(
                            production: production.goal.name,
                            symbol: terminal.description)
                    }
                    guard let kind = PL0TokenKind(grammarName: name) else {
                        throw PL0LanguageKitError.unsupportedToken(name)
                    }
                    symbols.append(.terminal(name: name, kind: kind))
                case .nonTerminal(let nonterminal):
                    symbols.append(.nonterminal(nonterminal.name))
                case .metaSymbol(let meta):
                    throw PL0LanguageKitError.unknownSymbol(
                        production: production.goal.name, symbol: meta.rawValue)
                }
            }
            productions.append(PL0ProductionDefinition(
                id: "p\(ordinal):\(production.goal.name)",
                lhs: production.goal.name, rhs: symbols))
        }
        let actualNonterminals = Set(PL0Nonterminal.allCases.map(\.rawValue))
        let missingNonterminals = actualNonterminals.subtracting(nonterminals).sorted()
        let unexpectedNonterminals = nonterminals.subtracting(actualNonterminals).sorted()
        guard missingNonterminals.isEmpty, unexpectedNonterminals.isEmpty else {
            throw PL0LanguageKitError.typedBindingMismatch(
                missing: missingNonterminals, unexpected: unexpectedNonterminals)
        }

        var keywords: [String: PL0TokenKind] = [:]
        var operators: [String: PL0TokenKind] = [:]
        for rule in specification.significantRules {
            guard case .literal(let literal) = rule.matcher,
                  let kind = PL0TokenKind(grammarName: rule.name) else { continue }
            if literal.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) {
                keywords[literal.lowercased()] = kind
            } else {
                operators[literal] = kind
            }
        }
        let artifact = PL0GrammarArtifact(
            artifactID: artifactID, revision: revision, source: source,
            fingerprint: StableFingerprint.fnv1a64(source),
            startSymbol: grammar.start.name, tokenDefinitions: definitions,
            skipPatterns: specification.triviaRules.map { $0.matcher.displaySource },
            productions: productions, lexicalSpecification: specification)
        return PL0LanguageKit(artifact: artifact,
                              keywordKinds: keywords, operatorKinds: operators)
    }

    public func requireArtifact(_ identity: GrammarArtifactIdentity) throws {
        guard identity.artifactID == artifact.artifactID,
              identity.revision == artifact.revision else {
            throw PL0LanguageKitError.artifactMismatch(
                expected: "\(artifact.artifactID)@\(artifact.revision)",
                actual: "\(identity.artifactID)@\(identity.revision)")
        }
        try artifact.requireFingerprint(identity.fingerprint)
    }

    func keywordKind(_ spelling: String) -> PL0TokenKind? {
        keywordKinds[spelling.lowercased()]
    }

    func operatorKind(_ spelling: String) -> PL0TokenKind? {
        operatorKinds[spelling]
    }
}

public enum PL0Nonterminal: String, CaseIterable, Sendable {
    case program = "Program"
    case block = "Block"
    case constPart = "ConstPart"
    case constDefinition = "ConstDefinition"
    case moreConsts = "MoreConsts"
    case varPart = "VarPart"
    case moreVars = "MoreVars"
    case procedures = "Procedures"
    case statement = "Statement"
    case moreStatements = "MoreStatements"
    case condition = "Condition"
    case relation = "Relation"
    case expression = "Expression"
    case sign = "Sign"
    case moreTerms = "MoreTerms"
    case term = "Term"
    case moreFactors = "MoreFactors"
    case factor = "Factor"
}

extension PL0TokenKind {
    fileprivate static let grammarTerminals = allCases.filter {
        $0 != .invalid && $0 != .endOfFile
    }

    public var grammarName: String {
        switch self {
        case .identifier: "IDENTIFIER"
        case .number: "NUMBER"
        case .const: "CONST"
        case .varKeyword: "VAR"
        case .procedure: "PROCEDURE"
        case .call: "CALL"
        case .begin: "BEGIN"
        case .end: "END"
        case .ifKeyword: "IF"
        case .then: "THEN"
        case .whileKeyword: "WHILE"
        case .doKeyword: "DO"
        case .odd: "ODD"
        case .plus: "PLUS"
        case .minus: "MINUS"
        case .star: "STAR"
        case .slash: "SLASH"
        case .equal: "EQUAL"
        case .notEqual: "NE"
        case .less: "LT"
        case .lessEqual: "LE"
        case .greater: "GT"
        case .greaterEqual: "GE"
        case .assign: "ASSIGN"
        case .comma: "COMMA"
        case .semicolon: "SEMICOLON"
        case .period: "PERIOD"
        case .leftParen: "LPAREN"
        case .rightParen: "RPAREN"
        case .invalid, .endOfFile: rawValue.uppercased()
        }
    }

    init?(grammarName: String) {
        guard let kind = Self.grammarTerminals.first(where: { $0.grammarName == grammarName }) else {
            return nil
        }
        self = kind
    }
}

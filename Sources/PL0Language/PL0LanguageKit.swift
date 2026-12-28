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
    /// Validated once at compilation. Metadata views cannot diverge from the
    /// identity used by parser guards, hot reload and experiment interchange.
    public let grammarIdentity: GrammarArtifactIdentity
    public var artifactID: String { grammarIdentity.artifactID }
    public var revision: UInt64 { grammarIdentity.revision }
    public let source: String
    public var fingerprint: String { grammarIdentity.fingerprint }
    public let startSymbol: String
    public let tokenDefinitions: [PL0TokenDefinition]
    public let skipPatterns: [String]
    let tokenGrammar: TokenNameGrammar
    /// Legacy typed view. Runtime construction consumes the shared configuration
    /// directly; only callers requesting this compatibility view materialize it.
    public var productions: [PL0ProductionDefinition] {
        tokenGrammar.productions.map { production in
            PL0ProductionDefinition(id: production.id, lhs: production.lhs,
                rhs: production.rhs.map { symbol in
                    switch symbol {
                    case .nonterminal(let name): return .nonterminal(name)
                    case .terminal(let name):
                        // Compilation validates every significant rule's typed binding.
                        guard let kind = PL0TokenKind(grammarName: name) else {
                            preconditionFailure("Invalid compiled PL/0 terminal: \(name)")
                        }
                        return .terminal(name: name, kind: kind)
                    }
                })
        }
    }
    public let lexicalSpecification: LexicalSpecification
    // Recovery can insert only concrete, case-sensitive grammar literals.
    let recoverySpellings: [String: String]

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
    /// Completion is a view of the validated grammar, not a second scanner table.
    /// Preserve the existing policy: alphabetic literal rules, lowercased and
    /// deduplicated. Lexer's artifact-driven scanner owns actual recognition.
    public var keywordSpellings: [String] {
        let spellings = artifact.recoverySpellings.values.compactMap { literal -> String? in
            guard literal.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else {
                return nil
            }
            return literal.lowercased()
        }
        return Set(spellings).sorted()
    }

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
        // Grammar owns notation parsing and lowering; this kit owns typed bindings.
        let grammar: Grammar
        do {
            grammar = try Grammar.compile(source: source)
        } catch let error as GrammarSourceCompilationError {
            throw PL0LanguageKitError.malformedProduction(error.description)
        }
        let specification = grammar.lexicalSpecification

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
        let tokenGrammar: TokenNameGrammar
        do { tokenGrammar = try grammar.tokenNameGrammar() }
        catch let error as TokenNameProjectionError {
            throw PL0LanguageKitError.unknownSymbol(production: error.production, symbol: error.symbol)
        }
        let actualNonterminals = Set(PL0Nonterminal.allCases.map(\.rawValue))
        let missingNonterminals = actualNonterminals.subtracting(nonterminals).sorted()
        let unexpectedNonterminals = nonterminals.subtracting(actualNonterminals).sorted()
        guard missingNonterminals.isEmpty, unexpectedNonterminals.isEmpty else {
            throw PL0LanguageKitError.typedBindingMismatch(
                missing: missingNonterminals, unexpected: unexpectedNonterminals)
        }

        // Use the shared identity contract for validation and fingerprinting.
        // Invalid metadata must throw here, rather than trap on a later read.
        let identity = try GrammarArtifactIdentity.sourceArtifact(
            id: artifactID, languageID: "pl0", revision: revision,
            notation: "Workbench", source: source, normalForm: "BNF")
        let recoverySpellings = Dictionary(uniqueKeysWithValues: specification.significantRules.compactMap { rule -> (String, String)? in
            guard case .literal(let spelling) = rule.matcher else { return nil }
            return (rule.name, spelling)
        })
        let artifact = PL0GrammarArtifact(
            grammarIdentity: identity, source: source,
            startSymbol: grammar.start.name, tokenDefinitions: definitions,
            skipPatterns: specification.triviaRules.map { $0.matcher.displaySource },
            tokenGrammar: tokenGrammar, lexicalSpecification: specification,
            recoverySpellings: recoverySpellings)
        return PL0LanguageKit(artifact: artifact)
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
    case assignmentTarget = "AssignmentTarget"
    case constantName = "ConstantName"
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

    private static let kindsByGrammarName = Dictionary(
        uniqueKeysWithValues: grammarTerminals.map { ($0.grammarName, $0) })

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
        guard let kind = Self.kindsByGrammarName[grammarName] else {
            return nil
        }
        self = kind
    }
}

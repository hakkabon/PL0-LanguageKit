import IncrementalParsing
import LanguageExperimentProtocol
import Parser

// PL/0 specializes the parser platform's language-neutral products. These
// aliases deliberately preserve the kit's public spelling while ownership and
// implementation remain in Incremental-Parsing and Parser.
public typealias SourceSnapshot = IncrementalInputSnapshot
public typealias SourceEdit = IncrementalInputEdit
public typealias SourceRange = IncrementalParsing.SourceRange
public typealias SourceLocation = SourcePosition

public typealias SyntaxOrigin = LanguageSyntaxOrigin
public typealias SyntaxNode = LanguageSyntaxNode<String>
public typealias CSTTerminalDisposition = ConcreteTerminalDisposition
public typealias CSTTerminal = ConcreteSyntaxTerminal<PL0TokenKind, String>
public typealias ConcreteSyntaxTree =
    LanguageConcreteSyntaxTree<String, PL0TokenKind, String>

public typealias DiagnosticSeverity = IncrementalParsing.DiagnosticSeverity
public typealias ParseDiagnostic = LanguageParseDiagnostic<PL0TokenKind>
public typealias RecoveryAction =
    LanguageRecoveryAction<PL0TokenKind, PL0Token>
public typealias RecoveryEvent =
    LanguageRecoveryEvent<PL0TokenKind, PL0Token>
public typealias RecoveryModel =
    LanguageRecoveryModel<PL0TokenKind, PL0Token>

public typealias ParserCapabilities = LanguageParserCapabilities
public typealias ParserDescriptor = LanguageParserDescriptor
public typealias ParseExpectation = LanguageParseExpectation<PL0TokenKind>
public typealias ParserReuseMetrics = LanguageParserReuseMetrics
public typealias ParserInput =
    LanguageParserInput<PL0Token, ParseDiagnostic>
public typealias ParserOutput =
    LanguageParserOutput<ConcreteSyntaxTree, ParseDiagnostic, RecoveryModel>

public protocol PL0ParserProtocol: LanguageParserProtocol
where Input == ParserInput, Output == ParserOutput {}

extension PL0Token: ConcreteSyntaxToken {
    public var concreteIdentity: String { id }
    public var concreteKind: PL0TokenKind { kind }
    public var concreteLexeme: String { lexeme }
    public var concreteRange: SourceRange { range }
    public var concretePosition: SourcePosition { location }
    public var isEndOfInput: Bool { kind == .endOfFile }
}

public extension ConcreteSyntaxTree {
    init(root: SyntaxNode, sourceTokens: [PL0Token],
         recoveryActions: [RecoveryAction] = []) {
        // Parser owns terminal ordering and dispositions; PL/0 supplies only
        // its identity spelling and compatibility position lookup.
        self.init(root: root, sourceTokens: sourceTokens,
                  recoveryActions: recoveryActions,
                  missingIdentity: { "missing:\($0):\($1.rawValue):\($2)" },
                  insertionPosition: { Self.insertionPosition(at: $0, tokens: sourceTokens) })
    }

    func outline() -> String {
        let terminalLines = terminals.map { terminal in
            let marker = switch terminal.disposition {
            case .source: ""
            case .missing: " [missing]"
            case .skipped: " [skipped]"
            }
            let spelling = terminal.lexeme.isEmpty
                ? terminal.kind.displayName
                : "\"\(terminal.lexeme.replacingOccurrences(of: "\n", with: "\\n"))\""
            return "  \(terminal.kind.rawValue) \(spelling) @\(terminal.range.location)..<\(terminal.range.end)\(marker)"
        }
        return ([root.outline(), "Terminals"] + terminalLines)
            .joined(separator: "\n")
    }

    private static func insertionPosition(
        at offset: Int, tokens: [PL0Token]
    ) -> SourcePosition {
        if let following = tokens.first(where: { $0.range.location >= offset }) {
            return SourcePosition(offset: offset, line: following.location.line,
                                  column: following.location.column)
        }
        guard let last = tokens.last else {
            return SourcePosition(offset: offset, line: 1, column: 1)
        }
        return SourcePosition(offset: offset, line: last.location.line,
                              column: last.location.column)
    }
}

public extension RecoveryAction {
    var summary: String {
        switch self {
        case let .insert(kind, offset):
            "insert \(kind.displayName) at \(offset)"
        case let .delete(token):
            "delete '\(token.lexeme)' at \(token.range.location)"
        }
    }

    var cost: Int { 1 }
}

public extension RecoveryModel {
    init(actions: [RecoveryAction], expectations: [ParseExpectation],
         diagnostics: [ParseDiagnostic]) {
        self.init(actions: actions, expectations: expectations, diagnostics: diagnostics,
                  eventIdentity: { "\($0):\($1.range.location):\($1.summary)" },
                  actionCost: { $0.cost })
    }
}

public extension ParserOutput {
    var root: SyntaxNode { syntaxTree.root }
    var recoveryActions: [RecoveryAction] { recovery.actions }
    var expectations: [ParseExpectation] { recovery.expectations }
}

public struct PL0ParseMetrics: Sendable, Equatable {
    public let sourceLength: Int
    public let tokenCount: Int
    public let lexingNanoseconds: UInt64
    public let parsingNanoseconds: UInt64
    public let recoveryCount: Int
    public let incrementalLexing: IncrementalLexMetrics
    public let incrementalParsing: ParserReuseMetrics

    public init(sourceLength: Int, tokenCount: Int, lexingNanoseconds: UInt64,
                parsingNanoseconds: UInt64, recoveryCount: Int,
                incrementalLexing: IncrementalLexMetrics,
                incrementalParsing: ParserReuseMetrics) {
        self.sourceLength = sourceLength
        self.tokenCount = tokenCount
        self.lexingNanoseconds = lexingNanoseconds
        self.parsingNanoseconds = parsingNanoseconds
        self.recoveryCount = recoveryCount
        self.incrementalLexing = incrementalLexing
        self.incrementalParsing = incrementalParsing
    }
}

public typealias ParseMetrics = PL0ParseMetrics

/// PL/0's aggregate result contains language-specific token and grammar
/// artifacts while its syntax, diagnostics, recovery and reuse values are
/// specializations of shared parser products.
/// Availability is independent of diagnostics: a repaired complete derivation
/// can still contain errors, and a total legacy result need not contain syntax.
public enum PL0SyntaxAvailability: String, Sendable, Equatable {
    case complete, partial, diagnosticsOnly
}

public struct PL0ParseResult: Sendable, Equatable {
    public let revision: SourceRevision
    public var version: UInt64 { revision.rawValue }
    public let parser: ParserDescriptor
    public let grammarArtifact: GrammarArtifactIdentity
    public let tokens: [PL0Token]
    public let losslessTokens: [PL0LosslessToken]
    public let syntaxTree: ConcreteSyntaxTree
    public let diagnostics: [ParseDiagnostic]
    public let recovery: RecoveryModel
    public let metrics: ParseMetrics
    public let syntaxAvailability: PL0SyntaxAvailability
    public let algorithmArtifact: ParserAlgorithmArtifact?

    public var root: SyntaxNode { syntaxTree.root }
    public var recoveryActions: [RecoveryAction] { recovery.actions }
    public var expectations: [ParseExpectation] { recovery.expectations }

    public init(
        version: UInt64, parser: ParserDescriptor,
        grammarArtifact: GrammarArtifactIdentity =
            PL0LanguageKit.bundled.artifact.grammarIdentity,
        tokens: [PL0Token], losslessTokens: [PL0LosslessToken] = [],
        syntaxTree: ConcreteSyntaxTree, diagnostics: [ParseDiagnostic],
        recovery: RecoveryModel, metrics: ParseMetrics,
        algorithmArtifact: ParserAlgorithmArtifact? = nil,
        syntaxAvailability: PL0SyntaxAvailability = .complete
    ) {
        self.revision = SourceRevision(version)
        self.parser = parser
        self.grammarArtifact = grammarArtifact
        self.tokens = tokens
        self.losslessTokens = losslessTokens
        self.syntaxTree = syntaxTree
        self.diagnostics = diagnostics
        self.recovery = recovery
        self.metrics = metrics
        self.syntaxAvailability = syntaxAvailability
        self.algorithmArtifact = algorithmArtifact
    }
}

public typealias ParseResult = PL0ParseResult

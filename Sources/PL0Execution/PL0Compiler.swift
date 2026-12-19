import IncrementalParsing
import PL0Language
import CompilerBridge

public enum PL0CompilationError: Error, Sendable, Equatable, CustomStringConvertible {
    case syntax([PL0Language.ParseDiagnostic])
    case semantic(message: String, range: SourceRange)

    public var description: String {
        switch self {
        case let .syntax(diagnostics):
            diagnostics.first?.message ?? "PL/0 syntax error"
        case let .semantic(message, _): message
        }
    }
}

/// Phase-5 compiler handoff: the shared analysis, Compiler package syntax
/// boundary, and executable PL/0 bytecode remain inspectable together.
public struct PL0CompilationArtifacts: Sendable {
    public let analysis: PL0Analysis
    public let compilerSyntax: EcosystemSyntaxNode
    public let program: PL0Program
}

/// Syntax-directed compiler for the controlled PL/0 language.
public struct PL0Compiler: Sendable {
    private let frontend: PL0Frontend

    public init() {
        self.init(frontend: PL0Frontend())
    }

    public init(frontend: PL0Frontend) {
        self.frontend = frontend
    }

    public func compile(_ snapshot: PL0Language.SourceSnapshot) throws -> PL0Program {
        try compile(snapshot.canonical)
    }

    public func compile(_ snapshot: IncrementalParsing.SourceSnapshot) throws -> PL0Program {
        try compile(frontend.prepare(snapshot))
    }

    public func compile(_ prepared: PL0PreparedFrontend) throws -> PL0Program {
        try compile(analyze(prepared))
    }

    public func analyze(_ prepared: PL0PreparedFrontend) -> PL0Analysis {
        let parsed = frontend.parse(prepared)
        return PL0Analysis(
            prepared: prepared, parse: parsed,
            semantics: PL0SemanticAnalyzer().analyze(prepared, parse: parsed))
    }

    public func compile(_ analysis: PL0Analysis) throws -> PL0Program {
        try compileArtifacts(analysis).program
    }

    public func compileArtifacts(_ analysis: PL0Analysis) throws -> PL0CompilationArtifacts {
        guard analysis.parse.revision == analysis.prepared.sourceSnapshot.revision,
              analysis.semantics.revision == analysis.prepared.sourceSnapshot.revision else {
            throw PL0CompilationError.semantic(message: "Compiler analysis revisions differ", range: .zero)
        }
        try frontend.languageKit.artifact.requireFingerprint(analysis.parse.grammarArtifact.fingerprint)
        try frontend.languageKit.artifact.requireFingerprint(
            analysis.prepared.grammarFingerprint)
        try frontend.languageKit.artifact.requireFingerprint(
            analysis.semantics.grammarFingerprint)
        guard analysis.parse.diagnostics.isEmpty else {
            throw PL0CompilationError.syntax(analysis.parse.diagnostics)
        }
        if let diagnostic = analysis.semantics.diagnostics.first {
            throw PL0CompilationError.semantic(
                message: diagnostic.message, range: diagnostic.range)
        }
        let program = try PL0BytecodeLowerer(
            syntax: analysis.parse.syntaxTree,
            semantics: analysis.semantics).compileProgram()
        return PL0CompilationArtifacts(
            analysis: analysis,
            compilerSyntax: PL0CompilerSyntaxAdapter().adapt(analysis),
            program: program)
    }
}

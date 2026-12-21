import Foundation
import IncrementalParsing
import LanguageExperimentProtocol
import PL0Conformance
import PL0Execution
import PL0Experiments
import PL0Language
import Testing

struct GrammarCSTTrialTests {
    static let validSources = PL0ConformanceCorpus.accepted + PL0ConformanceCorpus.mutationSeeds + [
        "begin end.", "begin;end.", "begin;;end.", "procedure p;;.",
        "if odd 1 then .", "while 1 < 0 do .",
        "begin if odd 1 then ; while 1 < 0 do end.",
        "var x; begin x := (((1))); end.",
        "procedure a; begin end; procedure b; begin call a end; call b.",
        " /*😀*/\r\nconst a=1,b=2;\r\nvar x,y;\r\nbegin x:=a + b; end. // 尾",
    ]

    private func analyses(_ source: String, kit: PL0LanguageKit = .bundled) throws -> (PL0Analysis, PL0Analysis) {
        let frontend = PL0ReferenceFrontend(languageKit: kit)
        // One shared lexical snapshot supplies both parsers. No second lexing,
        // reference-parser output or semantic facts enter the candidate path.
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(17)))
        let reference = frontend.parse(prepared)
        let candidate = try PL0GrammarCSTTrial(languageKit: kit).parse(prepared)
        return (
            PL0Analysis(prepared: prepared, parse: reference,
                semantics: PL0SemanticAnalyzer().analyze(prepared, parse: reference)),
            PL0Analysis(prepared: prepared, parse: candidate,
                semantics: PL0SemanticAnalyzer().analyze(prepared, parse: candidate)))
    }

    @Test(arguments: validSources)
    func validCorpusMatchesCanonicalCSTAndBindings(source: String) throws {
        let (reference, candidate) = try analyses(source)
        #expect(reference.parse.diagnostics.isEmpty)
        // Shared CST equality excludes arbitrary node IDs but includes shape,
        // source ranges, origins, terminal positions, spelling and dispositions.
        #expect(candidate.parse.syntaxTree == reference.parse.syntaxTree)
        #expect(candidate.parse.diagnostics == reference.parse.diagnostics)
        #expect(candidate.parse.tokens == reference.parse.tokens)
        #expect(candidate.parse.losslessTokens == reference.parse.losslessTokens)
        #expect(candidate.parse.grammarArtifact == reference.parse.grammarArtifact)
        #expect(candidate.parse.recoveryActions.isEmpty)
        #expect(candidate.parse.parser.id == "grammar-ll")
        #expect(!candidate.parse.metrics.incrementalParsing.incremental)
        #expect(candidate.parse.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(candidate.parse.metrics.incrementalParsing.parsedNodeCount == candidate.parse.root.nodeCount)
        #expect(candidate.semantics.symbols == reference.semantics.symbols)
        #expect(candidate.semantics.references == reference.semantics.references)
        #expect(candidate.semantics.scopes == reference.semantics.scopes)
        #expect(candidate.semantics.semanticTokens == reference.semantics.semanticTokens)
        #expect(candidate.semantics.diagnostics == reference.semantics.diagnostics)
    }

    struct ExecutionCase: Sendable {
        let source: String
        let globals: [String: Int]
    }
    static let executionCases = [
        ExecutionCase(source: ".", globals: [:]),
        ExecutionCase(source: "var x, y; begin x := -20 / 2 / 2 + 3 * (4 - 1); y := 0; while y < 3 do begin if odd y then x := x + 1; y := y + 1 end end.", globals: ["x": 5, "y": 3]),
        ExecutionCase(source: "const a = 2, b = 3; var x; procedure p; var y; begin y := a + b; x := x + y end; begin x := 0; call p; call p end.", globals: ["x": 10]),
        ExecutionCase(source: "var x; procedure p; var x; begin x := 99 end; begin x := 7; call p end.", globals: ["x": 7]),
        ExecutionCase(source: "var x; begin x := 0; if 1 = 1 then x := x + 1; if 1 # 2 then x := x + 1; if 1 < 2 then x := x + 1; if 1 <= 1 then x := x + 1; if 2 > 1 then x := x + 1; if 2 >= 2 then x := x + 1 end.", globals: ["x": 6]),
        ExecutionCase(source: "var x; begin x := +8 - 3 - 2; x := x * 2 / 3 end.", globals: ["x": 2]),
        ExecutionCase(source: "var x; procedure outer; procedure inner; x := x + 1; call inner; begin x := 0; call outer end.", globals: ["x": 1]),
    ]

    @Test(arguments: executionCases)
    func compilerAndExecutionMatchWithIndependentGoldenValues(example: ExecutionCase) throws {
        let (reference, candidate) = try analyses(example.source)
        #expect(candidate.parse.syntaxTree == reference.parse.syntaxTree)
        #expect(candidate.semantics.diagnostics.isEmpty)
        let compiler = PL0Compiler()
        let referenceProgram = try compiler.compile(reference)
        let candidateProgram = try compiler.compile(candidate)
        // Instruction equality includes authored source ranges, operands and IDs.
        #expect(candidateProgram == referenceProgram)
        let vm = PL0VirtualMachine(instructionLimit: 10_000)
        let referenceExecution = try vm.run(referenceProgram)
        let candidateExecution = try vm.run(candidateProgram)
        #expect(candidateExecution == referenceExecution)
        #expect(Dictionary(uniqueKeysWithValues: candidateExecution.globals.map { ($0.name, $0.value) }) == example.globals)
    }

    @Test(arguments: PL0ConformanceCorpus.rejected + [". ."])
    func malformedInputIsRejectedWithoutClaimingRecovery(source: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
        do {
            _ = try PL0GrammarCSTTrial().parse(prepared)
            Issue.record("The valid-input trial must not silently use a repaired or reference tree")
        } catch let error as PL0GrammarCSTTrialError {
            guard case .recognitionRejected = error else {
                Issue.record("Expected recognition rejection, got \(error)"); return
            }
        }
    }

    @Test func changedProductionChangesRecognitionWithoutSwiftParserChanges() throws {
        let original = PL0LanguageKit.bundled.artifact.source
        let changed = original.replacingOccurrences(of: "| CALL IDENTIFIER\n", with: "")
        #expect(changed != original)
        let kit = try PL0LanguageKit.compile(source: changed, revision: 2)
        let frontend = PL0ReferenceFrontend(languageKit: kit)
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: "call p."))
        // This expected divergence exposes the current production limitation:
        // the reference recognizer still accepts its hard-coded CALL rule.
        #expect(frontend.parse(prepared).diagnostics.isEmpty)
        do {
            _ = try PL0GrammarCSTTrial(languageKit: kit).parse(prepared)
            Issue.record("The native parser must honor the removed production")
        } catch let error as PL0GrammarCSTTrialError {
            guard case .recognitionRejected = error else { Issue.record("Wrong failure stage: \(error)"); return }
        }
        let (reference, candidate) = try analyses("var x; x := 1.", kit: kit)
        #expect(candidate.parse.syntaxTree == reference.parse.syntaxTree)
        #expect(candidate.parse.grammarArtifact.revision == 2)
        let compiler = PL0Compiler(frontend: PL0Frontend(languageKit: kit))
        #expect(try compiler.compile(candidate) == compiler.compile(reference))
        #expect(throws: PL0LanguageKitError.self) {
            try PL0GrammarCSTTrial(languageKit: kit).parse(PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: ".")))
        }
    }

    @Test func acceptedUnknownShapeFailsProjectionInsteadOfInventingSyntax() throws {
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "| CALL IDENTIFIER\n", with: "| CALL IDENTIFIER LPAREN RPAREN\n")
        let kit = try PL0LanguageKit.compile(source: source)
        let prepared = PL0ReferenceFrontend(languageKit: kit).prepare(IncrementalParsing.SourceSnapshot(text: "call p()."))
        do {
            _ = try PL0GrammarCSTTrial(languageKit: kit).parse(prepared)
            Issue.record("A new grammar shape requires an explicit role projection")
        } catch let error as PL0GrammarCSTTrialError {
            guard case .unsupportedProjection(let rule, let children) = error else { Issue.record("Wrong failure stage: \(error)"); return }
            #expect(rule == "Statement")
            #expect(children == ["CALL", "IDENTIFIER", "LPAREN", "RPAREN"])
        }
    }

    @Test func lexicalFailuresNeverEnterRecognition() {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: "@."))
        #expect(throws: PL0GrammarCSTTrialError.lexicalFailure) { try PL0GrammarCSTTrial().parse(prepared) }
    }
    @Test func experimentBundleRetainsNativeProvenanceWithoutFallbackOrReuseClaims() throws {
        let (reference, candidate) = try analyses("var x; x := 1.")
        let candidateRun = try candidate.parse.experimentRun(snapshot: candidate.prepared.snapshot,
            documentURI: "language-document://grammar-cst-trial")
        let referenceRun = try reference.parse.experimentRun(snapshot: reference.prepared.snapshot,
            documentURI: "language-document://grammar-cst-trial")
        #expect(candidateRun.execution.requested.id == "grammar-ll")
        #expect(candidateRun.execution.effective == candidateRun.execution.requested)
        #expect(!candidateRun.execution.usedFallback)
        #expect(candidateRun.execution.effective.algorithm == "LL(1) grammar CST projection")
        #expect(candidateRun.execution.effective.implementation == "LL-Parsing.LLParser + PL0-LanguageKit.PL0Language")
        #expect(candidateRun.status == .accepted)
        #expect(!candidateRun.reuse.incremental)
        #expect(candidateRun.reuse.measurements.allSatisfy { $0.reused == 0 })
        #expect(candidateRun.syntaxFingerprint == referenceRun.syntaxFingerprint)
        let bundle = try PL0ExperimentContract.bundle(id: "pl0-ll-cst-parity",
            title: "PL/0 grammar-driven CST parity", runs: [referenceRun, candidateRun])
        let decoded = try JSONDecoder().decode(LanguageExperimentBundle.self,
            from: JSONEncoder().encode(bundle))
        #expect(decoded == bundle)
    }

}

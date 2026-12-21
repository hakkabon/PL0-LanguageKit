import Foundation
import IncrementalParsing
import LanguageExperimentProtocol
import PL0Conformance
import PL0Execution
import PL0Experiments
import PL0Language
import Testing

struct RecoveredCSTParityTests {
    // These fixtures deliberately exercise matching repairs. A different repair
    // policy is a separate comparison, never an excuse to normalize away syntax.
    struct ContinuationCase {
        let source: String
        let kind: PL0TokenKind
        let offset: Int
    }
    static let continuations: [ContinuationCase] = [
        .init(source: "var x; begin x := 0 while x < 4 do x := x + 1 end.", kind: .semicolon, offset: 20),
        .init(source: "var x; procedure p; begin x := x + 1 end; begin x := 0 call p end.", kind: .semicolon, offset: 55),
        .init(source: "var x; begin x := 0; while x < 4  x := x + 1 end.", kind: .doKeyword, offset: 34),
        .init(source: "var x; begin if odd x  x := (x + 1) * 2 end.", kind: .then, offset: 23),
    ]
    static let matchingSources = [
        "var x x := 1.",
        "const a=1 var x; x:=a.",
        "const a=1,b=2 var x,y; begin x:=a; y:=b end.",
        "const a=1 var x begin x:=a end.",
        "var x; x := (1 + 2.",
        "var x; x := 1",
        "begin end",
        "var x",
        "const a=1",
        "var x; begin x := (1 + 2",
        "procedure p; var x; x:=1",
        "procedure p;; call p",
        "var x; x:=1. .",
        "var ; .",
        "call .",
        "const a = ; .",
        "var x; procedure p; var x; begin x:=2 end; begin x:=1; call p end",
        "/*😀*/\r\nvar x\r\nbegin x:=1 end.",
        "var x; begin x:=1 //😀\r\n",
    ] + continuations.map(\.source)

    @Test(arguments: matchingSources)
    func recoveredSyntaxAndBindingsMatchReference(_ text: String) throws {
        let frontend = PL0ReferenceFrontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(31)))
        let reference = frontend.parse(prepared)
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let candidate = try #require(evidence.parse)
        #expect(!candidate.diagnostics.isEmpty)
        #expect(candidate.recoveryActions == reference.recoveryActions)
        #expect(candidate.syntaxTree == reference.syntaxTree)
        #expect(candidate.tokens == reference.tokens)
        #expect(candidate.losslessTokens == reference.losslessTokens)
        #expect(candidate.grammarArtifact == reference.grammarArtifact)
        #expect(candidate.revision == reference.revision)
        #expect(candidate.parser.capabilities.contains(.errorRecovery))
        #expect(!candidate.metrics.incrementalParsing.incremental)
        #expect(candidate.metrics.incrementalParsing.reusedNodeCount == 0)
        #expect(candidate.metrics.recoveryCount == evidence.repairCost)
        #expect(candidate.metrics.incrementalParsing.parsedNodeCount == candidate.root.nodeCount)
        // Diagnostic wording/grouping remains engine-owned: LL diagnoses a
        // panic skip once with FIRST/FOLLOW, reference recovery reports individual
        // deletions. Preserve both rather than manufacture identical messages.
        #expect(candidate.diagnostics.allSatisfy {
            $0.severity == .error && $0.range.location >= 0 && $0.range.end <= text.utf16.count
        })
        let semantics = try compareSemantics(prepared, reference: reference, candidate: candidate)
        let compiler = PL0Compiler()
        do {
            _ = try compiler.compile(PL0Analysis(prepared: prepared, parse: candidate, semantics: semantics))
            Issue.record("Recovery evidence must not silently authorize compilation")
        } catch PL0CompilationError.syntax { /* Expected: diagnostics remain attached. */ }
    }

    @Test(arguments: continuations)
    func fixedContinuationRepairRetainsTheFollowingStatement(_ example: ContinuationCase) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(38)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let candidate = try #require(evidence.parse)
        #expect(candidate.recoveryActions == [.insert(kind: example.kind, at: example.offset)])
        #expect(candidate.diagnostics.count == 1)
        #expect(candidate.diagnostics.first?.expected == [example.kind])
        let original = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(original.indices))
        #expect(evidence.sourceMap.editRanges == [.init(location: example.offset, length: 0)])
        #expect(candidate.syntaxTree.terminals.filter { $0.disposition == .skipped }.isEmpty)
        #expect(candidate.syntaxTree.terminals.filter { $0.disposition == .missing }.map(\.kind) == [example.kind])
    }

    private func compareSemantics(_ prepared: PL0PreparedFrontend, reference: PL0ParseResult,
                                  candidate: PL0ParseResult, compareReferenceDiagnostics: Bool = true) throws -> PL0SemanticModel {
        let analyzer = PL0SemanticAnalyzer()
        let expected = analyzer.analyze(prepared, parse: reference)
        let actual = analyzer.analyze(prepared, parse: candidate)
        #expect(actual.symbols == expected.symbols)
        #expect(actual.references == expected.references)
        #expect(actual.scopes == expected.scopes)
        #expect(actual.semanticTokens == expected.semanticTokens)
        if compareReferenceDiagnostics { #expect(actual.diagnostics == expected.diagnostics) }
        for token in prepared.lexed.tokens where token.kind == .identifier {
            #expect(actual.declaration(referencedAt: token.range.location) == expected.declaration(referencedAt: token.range.location))
            #expect(actual.visibleSymbols(at: token.range.location) == expected.visibleSymbols(at: token.range.location))
        }
        return actual
    }

    @Test(arguments: GrammarCSTTrialTests.validSources)
    func acceptedInputUsesTheSameProjectionInRecoveryMode(_ text: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(32)))
        let trial = PL0GrammarCSTTrial()
        let strict = try trial.parse(prepared)
        let candidate = try #require(trial.parseRecovering(prepared).parse)
        #expect(candidate.syntaxTree == strict.syntaxTree)
        #expect(candidate.diagnostics.isEmpty && candidate.recoveryActions.isEmpty)
        _ = try compareSemantics(prepared, reference: strict, candidate: candidate)
    }

    @Test(arguments: ["var ; .", "call .", "const a = ; ."])
    func insertedSemanticTerminalsHaveNoAuthoredBinding(_ text: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(33)))
        let candidate = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).parse)
        let missing = candidate.syntaxTree.terminals.filter { $0.disposition == .missing }
        #expect(!missing.isEmpty)
        #expect(missing.allSatisfy { $0.range.length == 0 && $0.lexeme.isEmpty })
        let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: candidate)
        let authored = Set(candidate.syntaxTree.terminals.filter { $0.disposition == .source }.map(\.range))
        #expect(semantics.symbols.allSatisfy { authored.contains($0.declarationRange) })
        if text == "var ; ." || text == "call ." {
            #expect(semantics.symbols.isEmpty && semantics.references.isEmpty)
        }
    }

    @Test(arguments: ["", "var", "call", "const a =", "var x; x:=", "var x; x:=1 +"])
    func partialRecoveryNeverProducesAnAnalysisInput(_ text: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(34)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(evidence.validatedTree == nil)
        #expect(evidence.parse == nil)
    }

    @Test func deletionCampaignComparesEveryMatchingRepairWithoutNormalizingDifferences() throws {
        var compared = 0
        var partial = 0
        var partiallyAnalyzable = 0
        var different = 0
        var exceptionalSources: Set<String> = []
        for source in PL0ConformanceCorpus.mutationSeeds {
            let original = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
            for token in original.lexed.tokens where token.kind != .endOfFile {
                let text = (source as NSString).replacingCharacters(in:
                    NSRange(location: token.range.location, length: token.range.length), with: "")
                let frontend = PL0ReferenceFrontend()
                let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(36)))
                let reference = frontend.parse(prepared)
                let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
                guard let candidate = evidence.parse else {
                    exceptionalSources.insert(text)
                    #expect(evidence.validatedTree == nil)
                    if let analysis = evidence.partialAnalysis {
                        #expect(!evidence.complete && !analysis.parse.diagnostics.isEmpty)
                        // Missing-target recovery intentionally differs from the oracle's
                        // destructive interpretation of an RHS constant as a write.
                        // The target suite checks those diagnostics with source goldens.
                        _ = try compareSemantics(prepared, reference: reference, candidate: analysis.parse,
                            compareReferenceDiagnostics: !hasMissingTarget(analysis.parse.root))
                        partiallyAnalyzable += 1
                    }
                    partial += 1
                    continue
                }
                guard candidate.recoveryActions == reference.recoveryActions else {
                    exceptionalSources.insert(text)
                    different += 1
                    print("Different recovery policy: \(text.debugDescription), native \(candidate.recoveryActions.map(\.summary)), reference \(reference.recoveryActions.map(\.summary))")
                    continue
                }
                compared += 1
                let equalSyntax = candidate.syntaxTree == reference.syntaxTree
                #expect(equalSyntax, "Matching repairs for \(text.debugDescription)\nNative:\n\(candidate.syntaxTree.outline())\nReference:\n\(reference.syntaxTree.outline())")
                _ = try compareSemantics(prepared, reference: reference, candidate: candidate)
            }
        }
        // Changes to the exceptional set require an explicit named acceptance
        // decision, not just a new aggregate count. The named tests check each
        // case's source, service and abstention contract independently.
        #expect(exceptionalSources == RecoveryAcceptanceCorpus.exceptionalSources)
        #expect(compared == 39 && partial == 30 && different == 8 && partiallyAnalyzable == 19)
        print("Recovered parity deletion campaign: \(compared) matching repairs, \(partial) incomplete (\(partiallyAnalyzable) with partial analysis), \(different) different repair policies")
    }

    private func hasMissingTarget(_ node: SyntaxNode) -> Bool {
        node.kind == "MissingAssignmentTarget" || node.children.contains(where: hasMissingTarget)
    }

    @Test func recoveredExperimentBundlePreservesNativeEvidence() throws {
        let frontend = PL0ReferenceFrontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: "var x x:=1.", revision: .init(37)))
        let reference = frontend.parse(prepared)
        let candidate = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).parse)
        let actual = try candidate.experimentRun(snapshot: prepared.snapshot, documentURI: "language-document://recovered-cst-trial")
        let expected = try reference.experimentRun(snapshot: prepared.snapshot, documentURI: "language-document://recovered-cst-trial")
        #expect(actual.status == .recovered)
        #expect(!actual.execution.usedFallback)
        #expect(actual.execution.requested == actual.execution.effective)
        #expect(actual.execution.effective.implementation == "LL-Parsing.LLParser + PL0-LanguageKit.PL0Language")
        #expect(!actual.reuse.incremental && actual.reuse.measurements.allSatisfy { $0.reused == 0 })
        #expect(actual.syntaxFingerprint == expected.syntaxFingerprint)
        #expect(actual.recovery.edits.count == 1)
        let bundle = try PL0ExperimentContract.bundle(id: "pl0-recovered-cst-parity",
            title: "Recovered grammar CST parity", runs: [expected, actual])
        let decoded = try JSONDecoder().decode(LanguageExperimentBundle.self, from: JSONEncoder().encode(bundle))
        #expect(decoded == bundle)
    }

    @Test func differentRepairsRemainVisibleRatherThanClaimingExactParity() throws {
        let text = "var x; begin x:=1."
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: text, revision: .init(35)))
        let reference = PL0ReferenceFrontend().parse(prepared)
        let candidate = try #require(PL0GrammarCSTTrial().parseRecovering(prepared).parse)
        #expect(candidate.recoveryActions != reference.recoveryActions)
        #expect(candidate.recoveryActions.count == 1)
        #expect(candidate.syntaxTree != reference.syntaxTree)
        #expect(candidate.syntaxTree.terminals.filter { $0.disposition == .skipped }.isEmpty)
        let actual = PL0SemanticAnalyzer().analyze(prepared, parse: candidate)
        let expected = PL0SemanticAnalyzer().analyze(prepared, parse: reference)
        #expect(actual.symbols == expected.symbols)
        #expect(actual.references == expected.references)
        #expect(actual.diagnostics == expected.diagnostics)
    }
}

import Foundation
import IncrementalParsing
import PL0Conformance
import PL0Execution
import PL0Experiments
import PL0Language
import Testing

struct RecoveryAcceptanceTests {
    @Test func corpusHasUniqueNamesAndExplicitCoverage() {
        let cases = RecoveryAcceptanceCorpus.partial + RecoveryAcceptanceCorpus.differing
        let ids = cases.map(\.id) + RecoveryAcceptanceCorpus.abstentions.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(RecoveryAcceptanceCorpus.exceptionalSources.count == ids.count)
        #expect(RecoveryAcceptanceCorpus.partial.count == 19)
        #expect(RecoveryAcceptanceCorpus.differing.count == 8)
        #expect(RecoveryAcceptanceCorpus.abstentions.count == 11)
    }

    @Test(arguments: RecoveryAcceptanceCorpus.partial + RecoveryAcceptanceCorpus.differing)
    func reviewedSyntaxAndServices(_ example: RecoveryAcceptanceCorpus.Analyzable) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(120)))
        let evidence = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let original = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        let analysis: PL0Analysis
        var retained = Array(original.indices)
        switch example.outcome {
        case .partial(let holes, let anchor):
            #expect(!evidence.complete && evidence.validatedTree == nil && evidence.parse == nil)
            analysis = try #require(evidence.partialAnalysis)
            let missing = descendants(analysis.parse.root).filter { $0.origin == .recovered && $0.children.isEmpty }
            #expect(missing.map(\.kind) == holes)
            let offset = (example.source as NSString).range(of: anchor).location
            #expect(offset != NSNotFound)
            #expect(missing.allSatisfy { $0.range == .init(location: offset, length: 0) })
            #expect(missing.allSatisfy { hole in analysis.parse.diagnostics.contains { $0.range.location == hole.range.location } })
            #expect(analysis.parse.recoveryActions.isEmpty)
            #expect(analysis.parse.syntaxTree.terminals.allSatisfy { $0.disposition == .source })
        case .complete(let repair):
            let parsed = try #require(evidence.parse)
            #expect(evidence.complete && evidence.validatedTree != nil && evidence.partialAnalysis == nil)
            let semantics = PL0SemanticAnalyzer().analyze(prepared, parse: parsed)
            analysis = PL0Analysis(prepared: prepared, parse: parsed, semantics: semantics)
            let expectedAction: PL0Language.RecoveryAction
            switch repair {
            case .insertEnd:
                let period = try #require(original.last { $0.kind == .period })
                expectedAction = .insert(kind: .end, at: period.range.location)
                let missing = parsed.syntaxTree.terminals.filter { $0.disposition == .missing }
                #expect(missing.map(\.kind) == [.end])
                #expect(missing.allSatisfy { $0.range.length == 0 && $0.lexeme.isEmpty })
                #expect(parsed.syntaxTree.terminals.filter { $0.disposition == .skipped }.isEmpty)
            case .deleteFirstEnd, .deleteFirstNumber:
                let kind: PL0TokenKind = repair == .deleteFirstEnd ? .end : .number
                let index = try #require(original.firstIndex { $0.kind == kind })
                expectedAction = .delete(token: original[index])
                retained.removeAll { $0 == index }
                #expect(parsed.syntaxTree.terminals.filter { $0.disposition == .skipped }.map(\.range) == [original[index].range])
                #expect(parsed.syntaxTree.terminals.filter { $0.disposition == .missing }.isEmpty)
            }
            #expect(parsed.recoveryActions == [expectedAction])
            #expect(!descendants(parsed.root).contains { $0.kind.hasPrefix("Missing") })
            // The source-based expectation above is authoritative. Reference
            // inequality merely confirms this remains a policy comparison.
            #expect(parsed.recoveryActions != PL0ReferenceFrontend().parse(prepared).recoveryActions)
        }
        let parsed = analysis.parse
        #expect(!evidence.recovery.diagnostics.isEmpty && !parsed.diagnostics.isEmpty)
        #expect(parsed.diagnostics.count <= original.count * 2 + 4)
        #expect(parsed.diagnostics.allSatisfy { $0.severity == .error && $0.range.location >= 0 && $0.range.end <= example.source.utf16.count })
        #expect(parsed.tokens == prepared.lexed.tokens && parsed.losslessTokens == prepared.lexed.losslessTokens)
        #expect(parsed.syntaxTree.terminals.filter { $0.disposition == .source }.map(\.id) == retained.map { original[$0].id })
        #expect(evidence.sourceMap.tokens.compactMap(\.originalTokenIndex) == retained)
        #expect(!parsed.metrics.incrementalParsing.incremental && !analysis.semantics.reuseMetrics.incremental)
        try checkServices(example, analysis: analysis)
        do {
            _ = try PL0Compiler().compile(analysis)
            Issue.record("Acceptance case \(example.id) must not authorize compilation")
        } catch PL0CompilationError.syntax { }
    }

    @Test(arguments: RecoveryAcceptanceCorpus.abstentions)
    func knownLimitationsDoNotCertifyAnalysis(_ example: RecoveryAcceptanceCorpus.Abstention) throws {
        #expect(!example.limitation.isEmpty)
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source))
        let trial = PL0GrammarCSTTrial()
        let evidence = try trial.parseRecovering(prepared)
        #expect(!evidence.complete && evidence.validatedTree == nil)
        #expect(evidence.parse == nil && evidence.partialAnalysis == nil)
        #expect(!evidence.recovery.diagnostics.isEmpty)
        #expect(evidence.recovery.diagnostics.count <= prepared.lexed.tokens.count * 2 + 4)
        #expect(throws: (any Error).self) { try trial.parse(prepared) }
        // There is deliberately no compiler input. Do not manufacture a CST or
        // freeze the current destructive edits as an accepted repair strategy.
    }

    private func checkServices(_ example: RecoveryAcceptanceCorpus.Analyzable, analysis: PL0Analysis) throws {
        let tokens = analysis.parse.tokens.filter { $0.kind != .endOfFile }
        let model = analysis.semantics
        #expect(model.symbols.map(\.name) == example.symbols)
        #expect(model.scopes.count == (example.symbols.contains("p") ? 2 : 1))
        for symbol in model.symbols {
            let authored = try #require(tokens.first { $0.kind == .identifier && $0.lexeme == symbol.name })
            #expect(symbol.declarationRange == authored.range)
            let kind: PL0SymbolKind = symbol.name == "n" ? .constant : symbol.name == "p" ? .procedure : .variable
            #expect(symbol.kind == kind)
            #expect(symbol.constantValue == (kind == .constant ? 3 : nil))
        }
        let spellings = model.references.map { reference in tokens.first { $0.range == reference.range }?.lexeme }
        #expect(spellings == example.references.map(Optional.some))
        let declarations = Set(model.symbols.map(\.declarationRange))
        let expectedReferences = tokens.filter {
            $0.kind == .identifier && !declarations.contains($0.range) && !example.unresolved.contains($0.lexeme)
        }
        #expect(model.references.map(\.range) == expectedReferences.map(\.range))
        for reference in model.references {
            let name = try #require(tokens.first { $0.range == reference.range }?.lexeme)
            let definition = try #require(model.declaration(referencedAt: reference.range.location))
            #expect(definition.name == name)
            #expect(definition.declarationRange == model.symbols.first { $0.name == name }?.declarationRange)
            #expect(model.visibleSymbols(at: reference.range.location).contains { $0.id == definition.id })
        }
        #expect(model.diagnostics.map(\.message) == example.unresolved.map { "Unknown identifier '\($0)'" })
        for name in example.unresolved {
            let token = try #require(tokens.first { $0.kind == .identifier && $0.lexeme == name })
            #expect(model.diagnostics.contains { $0.range == token.range })
            #expect(model.declaration(referencedAt: token.range.location) == nil)
        }
        let sourceRanges = Set(tokens.map(\.range))
        #expect(model.semanticTokens.allSatisfy { sourceRanges.contains($0.range) })
    }

    private func descendants(_ node: SyntaxNode) -> [SyntaxNode] {
        [node] + node.children.flatMap(descendants)
    }
}

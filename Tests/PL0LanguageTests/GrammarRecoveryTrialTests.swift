import Foundation
import IncrementalParsing
import Parser
import PL0Conformance
import PL0Language
import PL0Experiments
import Testing

struct GrammarRecoveryTrialTests {
    @Test(arguments: [".", "var x; x := 1.", "begin end.", "/*😀*/\r\nvar x; x := 1."])
    func validInputsNeedNoRepair(_ source: String) throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(1)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(candidate.complete)
        #expect(candidate.repairCost == 0)
        #expect(candidate.recovery.diagnostics.isEmpty)
        #expect(candidate.sourceMap.tokens.allSatisfy { $0.originalTokenIndex != nil })
    }

    struct RecoveryCase {
        let source: String
        let candidateCost: Int
        let referenceCost: Int
        let complete: Bool
    }
    static let cases: [RecoveryCase] = [
        .init(source: "var x x := 1.", candidateCost: 4, referenceCost: 1, complete: false),
        .init(source: "begin call p.", candidateCost: 1, referenceCost: 3, complete: false),
        .init(source: "var x; x := (1 + 2.", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "var x; x := 1", candidateCost: 0, referenceCost: 1, complete: false),
        .init(source: "var x; x := 1. .", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "const a = 1 var x; x := a.", candidateCost: 2, referenceCost: 1, complete: true),
        .init(source: "/*😀*/\r\nvar x; begin x := (1 + 2 end.", candidateCost: 1, referenceCost: 1, complete: true),
    ]

    // Golden differences are adoption blockers, not permission to call partial
    // recovery successful. Improve these expectations only with repair evidence.
    @Test(arguments: cases)
    func malformedRepairCampaign(_ example: RecoveryCase) throws {
        let source = example.source
        let frontend = PL0Frontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(2)))
        let reference = frontend.parse(prepared)
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!reference.diagnostics.isEmpty)
        #expect(!candidate.recovery.diagnostics.isEmpty)
        #expect(candidate.repairCost == example.candidateCost)
        #expect(reference.recoveryActions.reduce(0) { $0 + $1.cost } == example.referenceCost)
        #expect(candidate.complete == example.complete)
        let expectedAnchors: [String: [SourceRange]] = [
            "var x x := 1.": [.init(location: 6, length: 7)],
            "begin call p.": [.init(location: 12, length: 1)],
            "var x; x := (1 + 2.": [.init(location: 18, length: 0)],
            "var x; x := 1": [],
            "var x; x := 1. .": [.init(location: 15, length: 1)],
            "const a = 1 var x; x := a.": [.init(location: 12, length: 5)],
            "/*😀*/\r\nvar x; begin x := (1 + 2 end.": [.init(location: 33, length: 0)],
        ]
        #expect(candidate.sourceMap.editRanges == expectedAnchors[source])
        // Primary diagnostic and repair ranges are separate evidence: a
        // missing terminal diagnoses lookahead, while its repair is zero-width.
        let diagnosticOffset = try #require(candidate.recovery.diagnostics.first).range.map {
            NSRange($0, in: source).location
        } ?? source.utf16.count
        let expectedOffset = expectedAnchors[source]?.first?.location ?? source.utf16.count
        #expect(diagnosticOffset == expectedOffset)
        for diagnostic in candidate.recovery.diagnostics {
            #expect(diagnostic.source == source)
            #expect(diagnostic.line > 0 && diagnostic.column > 0)
            if let range = diagnostic.range {
                let span = NSRange(range, in: source)
                #expect(span.location >= 0 && NSMaxRange(span) <= source.utf16.count)
            }
        }
        verifyLeaves(candidate, source: source)
        #expect(candidate.sourceMap.editRanges.allSatisfy { $0.location >= 0 && $0.end <= source.utf16.count })
        // Both parsers must retain authored-token identity. Missing terminals
        // have anchors only; they may never become declarations by accident.
        for token in candidate.sourceMap.tokens {
            if let original = token.originalTokenIndex {
                #expect(token.range == prepared.lexed.tokens[original].range)
            } else { #expect(token.range.length == 0) }
        }
        print("Recovery trial: \(source.debugDescription), candidate cost \(candidate.repairCost), reference cost \(reference.recoveryActions.reduce(0) { $0 + $1.cost }), ns \(candidate.elapsedNanoseconds), anchors \(candidate.sourceMap.editRanges.map { "\($0.location):\($0.length)" })")
    }

    /// Every deletion is a fresh prepared revision: this is a recovery campaign,
    /// not an incremental-state-reuse claim. It exercises both useful repairs
    /// and honest failures over grammar-shaped edits without a token fallback.
    @Test func singleTokenDeletionCampaignPreservesSourceOwnership() throws {
        for source in PL0ConformanceCorpus.mutationSeeds {
            let original = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(4)))
            for token in original.lexed.tokens where token.kind != .endOfFile {
                let changed = (source as NSString).replacingCharacters(in:
                    NSRange(location: token.range.location, length: token.range.length), with: "")
                let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: changed, revision: .init(5)))
                let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
                #expect(candidate.sourceMap.tokens.allSatisfy {
                    $0.range.location >= 0 && $0.range.end <= changed.utf16.count
                })
                verifyLeaves(candidate, source: changed)
                if candidate.recovery.diagnostics.isEmpty {
                    #expect(candidate.complete)
                    #expect(candidate.repairCost == 0)
                }
            }
        }
    }

    private func verifyLeaves(_ candidate: PL0GrammarRecoveryTrialResult, source: String) {
        guard let tree = candidate.validatedTree else { return }
        func leaves(_ tree: ParseTree) -> [SourceRange] {
            switch tree {
            case .leaf(let range):
                let span = NSRange(range, in: source)
                return [.init(location: span.location, length: span.length)]
            case .node(_, let children): return children.flatMap(leaves)
            case .empty: return []
            }
        }
        #expect(leaves(tree) == candidate.sourceMap.tokens.map(\.range))
    }

    @Test func abandonedNonterminalDoesNotCertifyCompleteRepair() throws {
        let prepared = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: "var x; x := .", revision: .init(3)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!candidate.complete)
        #expect(candidate.validatedTree == nil)
    }
}

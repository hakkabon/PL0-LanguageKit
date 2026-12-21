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
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(1)))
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
        .init(source: "var x x := 1.", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "begin call p.", candidateCost: 1, referenceCost: 3, complete: true),
        .init(source: "var x; x := (1 + 2.", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "var x; x := 1", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "var x; x := 1. .", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "const a = 1 var x; x := a.", candidateCost: 1, referenceCost: 1, complete: true),
        .init(source: "/*😀*/\r\nvar x; begin x := (1 + 2 end.", candidateCost: 1, referenceCost: 1, complete: true),
    ]

    // Golden differences are adoption blockers, not permission to call partial
    // recovery successful. Improve these expectations only with repair evidence.
    @Test(arguments: cases)
    func malformedRepairCampaign(_ example: RecoveryCase) throws {
        let source = example.source
        let frontend = PL0ReferenceFrontend()
        let prepared = frontend.prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(2)))
        let reference = frontend.parse(prepared)
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!reference.diagnostics.isEmpty)
        #expect(!candidate.recovery.diagnostics.isEmpty)
        #expect(candidate.repairCost == example.candidateCost)
        #expect(reference.recoveryActions.reduce(0) { $0 + $1.cost } == example.referenceCost)
        #expect(candidate.complete == example.complete)
        let expectedAnchors: [String: [SourceRange]] = [
            "var x x := 1.": [.init(location: 6, length: 0)],
            "begin call p.": [.init(location: 12, length: 0)],
            "var x; x := (1 + 2.": [.init(location: 18, length: 0)],
            "var x; x := 1": [.init(location: 13, length: 0)],
            "var x; x := 1. .": [.init(location: 15, length: 1)],
            "const a = 1 var x; x := a.": [.init(location: 12, length: 0)],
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

    struct SeparatorCase {
        let source: String
        let names: [String]
        let repairs: Int
    }
    static let separators: [SeparatorCase] = [
        .init(source: "var x x := 1.", names: ["x"], repairs: 1),
        .init(source: "const a = 1 var x; x := a.", names: ["a", "x"], repairs: 1),
        .init(source: "const a=1,b=2 var x,y; begin x:=a; y:=b end.", names: ["a", "b", "x", "y"], repairs: 1),
        .init(source: "const a=1 var x begin x:=a end.", names: ["a", "x"], repairs: 2),
        .init(source: "procedure p; var x x:=1; call p.", names: ["p", "x"], repairs: 1),
        .init(source: "var x procedure p; begin x:=1 end; call p.", names: ["x", "p"], repairs: 1),
        .init(source: "/*😀*/\r\nvar x\r\nbegin x:=1 end.", names: ["x"], repairs: 1),
    ]

    @Test(arguments: separators)
    func declarationSeparatorsRetainGrammarOwnedDeclarations(_ example: SeparatorCase) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(6)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let tree = try #require(candidate.validatedTree)
        #expect(candidate.recovery.status == .recovered)
        #expect(candidate.repairCost == example.repairs)
        #expect(candidate.recovery.recoveryEdits.count == example.repairs)
        for edit in candidate.recovery.recoveryEdits {
            guard case .insert(let terminal, _) = edit else {
                Issue.record("Missing separators must not delete declarations or statements")
                continue
            }
            #expect(terminal.description == "\"SEMICOLON\"")
        }
        // Every authored token survives in order. Inserted punctuation has no
        // authored identity and cannot masquerade as a declaration name.
        let original = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        #expect(candidate.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(original.indices))
        #expect(candidate.sourceMap.tokens.filter { $0.originalTokenIndex == nil }.count == example.repairs)
        #expect(candidate.sourceMap.editRanges.allSatisfy { $0.length == 0 })
        #expect(candidate.recovery.diagnostics.allSatisfy { $0.reason == .missingToken })
        #expect(declarationNames(tree, source: example.source) == example.names)
        verifyLeaves(candidate, source: example.source)
    }

    /// Test oracle over native grammar roles, not a production semantic adapter.
    private func declarationNames(_ tree: ParseTree, source: String) -> [String] {
        guard case .node(let rule, let children) = tree else { return [] }
        let nameIndex: Int? = switch rule.name {
        case "ConstantName": 0
        case "VarPart", "MoreVars", "Procedures": 1
        default: nil
        }
        var names: [String] = []
        if let index = nameIndex, children.indices.contains(index), case .leaf(let range) = children[index] {
            names.append(String(source[range]))
        }
        return names + children.flatMap { declarationNames($0, source: source) }
    }

    struct EOFCase {
        let source: String
        let inserted: [PL0TokenKind]
        let names: [String]
    }
    static let eofCases: [EOFCase] = [
        .init(source: "var x; x := 1", inserted: [.period], names: ["x"]),
        .init(source: "begin end", inserted: [.period], names: []),
        .init(source: "var x", inserted: [.semicolon, .period], names: ["x"]),
        .init(source: "const a=1", inserted: [.semicolon, .period], names: ["a"]),
        .init(source: "var x; begin x := (1 + 2", inserted: [.rightParen, .end, .period], names: ["x"]),
        .init(source: "procedure p; var x; x:=1", inserted: [.semicolon, .period], names: ["p", "x"]),
        .init(source: "var x; begin x:=1 //😀\r\n", inserted: [.end, .period], names: ["x"]),
    ]

    @Test(arguments: eofCases)
    func finalPunctuationRetainsAuthoredTokensAndDeclarationNames(_ example: EOFCase) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: example.source, revision: .init(7)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        let tree = try #require(candidate.validatedTree)
        #expect(candidate.recovery.status == .recovered)
        #expect(candidate.repairCost == example.inserted.count)
        let original = prepared.lexed.tokens.filter { $0.kind != .endOfFile }
        var inserted: [String] = []
        for edit in candidate.recovery.recoveryEdits {
            guard case .insert(let terminal, let position) = edit else {
                Issue.record("EOF completion must not delete authored input")
                continue
            }
            #expect(position == original.count)
            inserted.append(terminal.description)
        }
        #expect(inserted == example.inserted.map { "\"\($0.grammarName)\"" })
        #expect(candidate.sourceMap.tokens.compactMap(\.originalTokenIndex) == Array(original.indices))
        #expect(candidate.sourceMap.tokens.filter { $0.originalTokenIndex == nil }.count == example.inserted.count)
        #expect(candidate.sourceMap.editRanges == example.inserted.map { _ in
            SourceRange(location: example.source.utf16.count, length: 0)
        })
        #expect(candidate.recovery.diagnostics.allSatisfy { $0.reason == .missingToken && $0.source == example.source })
        #expect(declarationNames(tree, source: example.source) == example.names)
        verifyLeaves(candidate, source: example.source)
    }

    @Test(arguments: ["", "var", "var x,", "const a =", "const a=1,", "call", "procedure", "var x; x :=", "var x; x := 1 +", "var x; x := ("])
    func incompleteSemanticContentIsNotReplacedByEOFPunctuation(_ source: String) throws {
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(8)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        // Legacy FOLLOW resynchronization can label an empty abandoned start
        // rule 'recovered'. Strict replay, not that label, gates completeness.
        if !source.isEmpty { #expect(candidate.recovery.status == .rejected) }
        #expect(!candidate.complete)
        for edit in candidate.recovery.recoveryEdits {
            guard case .insert(let terminal, _) = edit else { continue }
            #expect(terminal.description != "\"IDENTIFIER\"" && terminal.description != "\"NUMBER\"")
        }
    }

    /// Every deletion is a fresh prepared revision: this is a recovery campaign,
    /// not an incremental-state-reuse claim. It exercises both useful repairs
    /// and honest failures over grammar-shaped edits without a token fallback.
    @Test func singleTokenDeletionCampaignPreservesSourceOwnership() throws {
        for source in PL0ConformanceCorpus.mutationSeeds {
            let original = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: source, revision: .init(4)))
            for token in original.lexed.tokens where token.kind != .endOfFile {
                let changed = (source as NSString).replacingCharacters(in:
                    NSRange(location: token.range.location, length: token.range.length), with: "")
                let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: changed, revision: .init(5)))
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
        let prepared = PL0ReferenceFrontend().prepare(IncrementalParsing.SourceSnapshot(text: "var x; x := .", revision: .init(3)))
        let candidate = try PL0GrammarCSTTrial().parseRecovering(prepared)
        #expect(!candidate.complete)
        #expect(candidate.validatedTree == nil)
    }
}

import Foundation
import IncrementalParsing
import PL0Language
import Testing

@Test func typingRecoveryPreservesFollowingAssignmentsAndReturnsToCleanSyntax() async throws {
    let provider = PL0Provider()
    let tooling = provider.makeSession()
    let parser = PL0LanguageSession()
    var source = IncrementalParsing.SourceSnapshot(
        text: "var x, y, z; begin x := 1; y := 2; z := 3 end.", revision: .init(1))
    _ = try await tooling.analyze(source)
    _ = await parser.parse(source)

    let edits = [
        ("; y", " y", 1),       // Backspace over a separator.
        ("begin ", "begin  ", 1), // Move the existing diagnostic.
        ("1 y", "1; y", 0),     // Type the separator again.
        ("end.", "end", 1),     // Temporarily omit the terminator.
        ("end", "end.", 0),
    ]
    let required: Set<String> = ["y := 2", "z := 3"]
    for (target, replacement, expectedCost) in edits {
        let range = (source.text as NSString).range(of: target)
        try #require(range.location != NSNotFound)
        let change = try IncrementalParsing.SourceEdit(
            baseRevision: source.revision,
            range: .init(location: range.location, length: range.length),
            replacement: replacement).applying(to: source)
        source = change.after
        let analysis = try await tooling.analyze(source, change: change)
        let parsed = await parser.parse(source, change: change)
        let fresh = try await provider.makeSession().analyze(source)
        let freshParse = PL0Frontend().parse(PL0Language.SourceSnapshot(source))
        func observation(_ analysis: LanguageProviderAnalysis, _ parse: ParseResult)
            -> RecoveryQualityObservation {
            let text = source.text as NSString
            func assignments(_ node: SyntaxNode) -> [String] {
                if node.kind == "Assignment" {
                    return [text.substring(with: NSRange(
                        location: node.range.location, length: node.range.length))]
                }
                return node.children.flatMap(assignments)
            }
            return .init(revision: source.revision, diagnostics: analysis.diagnostics,
                         repairs: analysis.recoveryEdits,
                         preservedConstructs: Set(assignments(parse.root)).intersection(required))
        }
        let observed = observation(analysis, parsed)
        #expect(RecoveryQualityCampaign.violations(
            incremental: observed, fresh: observation(fresh, freshParse),
            budget: .init(maximumRepairCost: expectedCost,
                          maximumDiagnostics: expectedCost, requiredConstructs: required)).isEmpty,
            "after replacing \(target) with \(replacement)")
        #expect(observed.repairs.map(\.cost).reduce(0, +) == expectedCost)
        if expectedCost == 0 { #expect(observed.diagnostics.isEmpty) }
    }
}

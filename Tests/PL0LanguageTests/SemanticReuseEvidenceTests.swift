import IncrementalParsing
import Testing
@testable import PL0Language

@Test(arguments: [false, true])
func semanticReuseProjectionKeepsPublishedEvidence(incremental: Bool) {
    let removed = incremental ? 2 : 0
    let metrics = PL0SemanticReuseMetrics(
        incremental: incremental, baseVersion: incremental ? 1 : nil, reusedSymbolCount: incremental ? 2 : 0,
        rebuiltSymbolCount: 3, reusedReferenceCount: incremental ? 5 : 0,
        rebuiltReferenceCount: 4, dependencyInvalidationCount: removed)
    let expected = IncrementalExecutionEvidence(
        strategy: incremental ? .incremental : .full,
        measurements: [.init(dimension: .semanticNodes,
                             reused: incremental ? 7 : 0, rebuilt: 7, removed: removed,
                             strategy: incremental ? "stable-binding-dependency-cache" : "full-semantic-analysis")])
    #expect(metrics.incrementalEvidence == expected)
}

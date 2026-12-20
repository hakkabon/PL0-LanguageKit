// Import only the kit: its existing metrics alias must retain the public
// evidence method after the implementation moves to Parser.
import PL0Language
import Testing

struct PL0ParserEvidenceCompatibilityTests {
    @Test func publicMetricsAliasPreservesEvidenceAccess() {
        let metrics = ParserReuseMetrics(reusedNodeCount: 3, reusedTokenCount: 4,
                                         parsedNodeCount: 2, incremental: true)
        let evidence = metrics.incrementalEvidence(totalTokenCount: 7)
        #expect(evidence.strategy == .incremental)
        #expect(evidence.measurements.count == 2)
        let tokens = evidence.measurements.first { $0.dimension == .tokens }
        let nodes = evidence.measurements.first { $0.dimension == .syntaxNodes }
        #expect(tokens?.reused == 4)
        #expect(tokens?.rebuilt == 3)
        #expect(nodes?.reused == 3)
        #expect(nodes?.rebuilt == 2)
        #expect(evidence.measurements.allSatisfy { $0.strategy == nil })
    }
}

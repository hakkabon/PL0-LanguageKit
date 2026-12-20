// Deliberately import only the kit: callers must keep seeing the evidence
// property through its existing public metrics alias after ownership moves.
import PL0Language
import Testing

struct PL0LexicalEvidenceCompatibilityTests {
    @Test func existingMetricsAccessUsesLexerEvidence() {
        var tokenizer = PL0IncrementalTokenizer()
        let result = tokenizer.tokenize(SourceSnapshot(version: 1, text: ""))
        let metrics: IncrementalLexMetrics = result.metrics
        let evidence = metrics.incrementalEvidence
        #expect(evidence.strategy == .full)
        #expect(evidence.measurements.count == 1)
        #expect(evidence.measurements.first?.dimension == .tokens)
        #expect(evidence.measurements.first?.reused == 0)
        #expect(evidence.measurements.first?.rebuilt == 1) // EOF, unchanged convention.
        #expect(evidence.measurements.first?.strategy == "full-tokenization")
    }
}

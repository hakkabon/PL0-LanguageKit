import Foundation
import IncrementalParsing
import PL0Experiments
import Testing
@testable import PL0Language

/// Opt-in optimized kernel comparison, separate from correctness test timing.
/// Both engines consume one shared lexical snapshot, including stable token IDs.
@Suite("PL/0 LL responsiveness", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["PL0_LL_RESPONSIVENESS"] == "1"))
struct PL0LLResponsivenessBenchmarkTests {
    private let policy = IncrementalMeasurementProtocol(id: "pl0-ll-responsiveness-v1",
        warmupIterations: 3, measurementIterations: 21)

    private enum BenchmarkFailure: Error { case missingAnalysis }

    private struct Scenario {
        let id: String
        let needle: String
        let replacement: String
        var recovery: Bool { id == "missing-end" || id == "missing-operand" }
    }
    private struct Sample: Codable {
        let totalNS: UInt64
        let lexicalNS: UInt64
        let analysisNS: UInt64
        let coreNS: UInt64
        let semanticAndOverheadNS: UInt64?
        let setupNS: UInt64
        let reusedTokens: Int
        let reusedRules: Int?
        let reusedNodes: Int
        let reusedBindings: Int
        let invalidations: Int
        let diagnostics: Int
    }
    private struct Record: Codable {
        let scenario: String
        let engine: String
        let statements: Int
        let utf16: Int
        let tokens: Int
        let samples: [Sample]
    }

    @Test(arguments: [50, 250, 750].filter { size in
        ProcessInfo.processInfo.environment["PL0_LL_SIZES"].map { $0.split(separator: ",").contains(String(size)[...]) } ?? true
    })
    func compareReleaseResponsiveness(statements: Int) throws {
        #if DEBUG
        Issue.record("Responsiveness measurements require -c release")
        return
        #else
        let base = "const n=3; var x; begin " + (0..<statements).map {
            $0 == 0 ? "x:=0" : "x:=x+n+\($0 % 10)"
        }.joined(separator: "; ") + " end."
        let scenarios = [
            Scenario(id: "cold", needle: "", replacement: ""),
            Scenario(id: "value-tail", needle: "\((statements - 1) % 10) end.", replacement: "8 end."),
            Scenario(id: "binding-change", needle: "n=3", replacement: "n=4"),
            Scenario(id: "unicode-prefix", needle: "const", replacement: "/*😀*/\r\nconst"),
            Scenario(id: "missing-end", needle: "end.", replacement: "."),
            Scenario(id: "missing-operand", needle: "\((statements - 1) % 10) end.", replacement: " end."),
            Scenario(id: "repair-after-error", needle: "end.", replacement: ".")
        ]
        _ = PL0LanguageKit.bundled // Shared artifact initialization is not per document.
        for scenario in scenarios {
            if let selected = ProcessInfo.processInfo.environment["PL0_LL_SCENARIOS"],
               !selected.split(separator: ",").contains(scenario.id[...]) { continue }
            var referenceSamples: [Sample] = []
            var nativeSamples: [Sample] = []
            var size = 0
            var tokenCount = 0
            for iteration in 0..<(policy.warmupIterations + policy.measurementIterations) {
                var tokenizer = PL0IncrementalTokenizer()
                let setupStart = ContinuousClock.now
                var native = PL0GrammarCSTSession()
                let nativeSetup = elapsed(setupStart)
                let referenceStart = ContinuousClock.now
                var reference = PL0ReferenceParserState(languageKit: .bundled)
                var semantics = PL0IncrementalSemanticAnalyzer()
                let referenceSetup = elapsed(referenceStart)
                var snapshot = IncrementalParsing.SourceSnapshot(text: base)
                let prepared: PL0PreparedFrontend
                let lexicalNS: UInt64
                if scenario.id == "cold" {
                    let result = prepare(snapshot, change: nil, tokenizer: &tokenizer)
                    prepared = result.0; lexicalNS = result.1
                } else {
                    let initial = prepare(snapshot, change: nil, tokenizer: &tokenizer).0
                    _ = try native.analyze(initial)
                    _ = referenceAnalysis(initial, state: &reference, semantics: &semantics)
                    let change = try edit(snapshot, scenario: scenario)
                    snapshot = change.after
                    let changed = prepare(snapshot, change: change, tokenizer: &tokenizer)
                    if scenario.id == "repair-after-error" {
                        _ = try native.analyze(changed.0)
                        _ = referenceAnalysis(changed.0, state: &reference, semantics: &semantics)
                        let period = (snapshot.text as NSString).range(of: ".", options: .backwards).location
                        let restored = try IncrementalParsing.SourceEditBatch(baseRevision: snapshot.revision,
                            resultRevision: .init(2), replacements: [.init(range: .init(location: period, length: 0), replacement: "end")]).applying(to: snapshot)
                        let result = prepare(restored.after, change: restored, tokenizer: &tokenizer)
                        prepared = result.0; lexicalNS = result.1
                    } else { prepared = changed.0; lexicalNS = changed.1 }
                }
                var ref: PL0Analysis!
                var nat: PL0GrammarCSTSessionResult!
                var refTime: UInt64 = 0
                var refCore: UInt64 = 0
                var nativeTime: UInt64 = 0
                func runReference() {
                    let start = ContinuousClock.now
                    let parsed = PL0ReferenceFrontend().parse(prepared, state: &reference)
                    refCore = elapsed(start)
                    ref = PL0Analysis(prepared: prepared, parse: parsed,
                        semantics: semantics.analyze(prepared, parse: parsed))
                    refTime = elapsed(start)
                }
                func runNative() throws {
                    let start = ContinuousClock.now
                    nat = try native.analyze(prepared)
                    nativeTime = elapsed(start)
                }
                // Alternate which engine runs first; all validation is outside
                // these intervals. No assertion or printing enters a sample.
                if iteration % 2 == 0 { runReference(); try runNative() }
                else { try runNative(); runReference() }
                // Avoid recursive debug reflection of the wrapper's large LL
                // tree. These checks remain outside the timed intervals.
                guard let actual = nat.analysis else {
                    Issue.record("Native analysis unavailable for \(scenario.id)")
                    throw BenchmarkFailure.missingAnalysis
                }
                let freshReference = PL0ReferenceFrontend().parse(prepared)
                try check(ref, fresh: PL0Analysis(prepared: prepared, parse: freshReference,
                    semantics: PL0SemanticAnalyzer().analyze(prepared, parse: freshReference)))
                let fresh = try PL0GrammarCSTTrial().parseRecovering(prepared)
                guard let freshParse = fresh.parse ?? fresh.partialAnalysis?.parse else {
                    Issue.record("Fresh analysis unavailable for \(scenario.id)")
                    throw BenchmarkFailure.missingAnalysis
                }
                let freshModel = PL0SemanticAnalyzer().analyze(prepared, parse: freshParse)
                try check(actual, fresh: PL0Analysis(prepared: prepared, parse: freshParse, semantics: freshModel))
                if !scenario.recovery {
                    #expect(actual.parse.syntaxTree == ref.parse.syntaxTree)
                    #expect(actual.semantics.symbols == ref.semantics.symbols && actual.semantics.references == ref.semantics.references)
                } else {
                    #expect(!actual.parse.diagnostics.isEmpty && !ref.parse.diagnostics.isEmpty)
                    if scenario.id == "missing-operand" {
                        let complete = nat.evidence.complete
                        let hasFreshPartial = fresh.partialAnalysis != nil
                        #expect(!complete && hasFreshPartial)
                    }
                }
                if iteration >= policy.warmupIterations {
                    let cold = scenario.id == "cold"
                    referenceSamples.append(sample(ref, total: refTime, lexical: lexicalNS, core: refCore,
                        setup: referenceSetup, cold: cold, rules: nil, partial: false))
                    nativeSamples.append(sample(actual, total: nativeTime, lexical: lexicalNS, core: nat.evidence.elapsedNanoseconds,
                        setup: nativeSetup, cold: cold, rules: nat.evidence.nativeReuse?.reusedRules, partial: nat.evidence.parse == nil))
                }
                size = prepared.sourceSnapshot.utf16Count
                tokenCount = prepared.lexed.tokens.count - 1
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for (engine, samples) in [("reference", referenceSamples), ("grammar-ll", nativeSamples)] {
                let record = Record(scenario: scenario.id, engine: engine, statements: statements,
                    utf16: size, tokens: tokenCount, samples: samples)
                let data = try encoder.encode(record)
                if let directory = ProcessInfo.processInfo.environment["PL0_LL_RECORD_DIR"] {
                    let url = URL(fileURLWithPath: directory).appendingPathComponent("\(statements)-\(scenario.id)-\(engine).json")
                    try data.write(to: url, options: .atomic)
                }
                print("PL0LLRESP \(statements) \(scenario.id) \(engine) complete")
            }
        }
        #endif
    }

    private func referenceAnalysis(_ prepared: PL0PreparedFrontend, state: inout PL0ReferenceParserState,
        semantics: inout PL0IncrementalSemanticAnalyzer) -> PL0Analysis {
        let parsed = PL0ReferenceFrontend().parse(prepared, state: &state)
        return .init(prepared: prepared, parse: parsed, semantics: semantics.analyze(prepared, parse: parsed))
    }
    private func check(_ actual: PL0Analysis, fresh: PL0Analysis) throws {
        #expect(actual.parse.syntaxTree == fresh.parse.syntaxTree)
        #expect(actual.parse.diagnostics == fresh.parse.diagnostics && actual.parse.recoveryActions == fresh.parse.recoveryActions)
        #expect(actual.semantics.symbols == fresh.semantics.symbols && actual.semantics.references == fresh.semantics.references)
        #expect(actual.semantics.scopes == fresh.semantics.scopes && actual.semantics.semanticTokens == fresh.semantics.semanticTokens)
        #expect(actual.semantics.diagnostics == fresh.semantics.diagnostics)
    }
    private func sample(_ analysis: PL0Analysis, total: UInt64, lexical: UInt64, core: UInt64,
        setup: UInt64, cold: Bool, rules: Int?, partial: Bool) -> Sample {
        let work = analysis.parse.metrics.incrementalParsing
        let binding = analysis.semantics.reuseMetrics
        return .init(totalNS: total + lexical + (cold ? setup : 0), lexicalNS: lexical,
            analysisNS: total, coreNS: core, semanticAndOverheadNS: partial ? nil : total - min(core, total),
            setupNS: setup, reusedTokens: work.reusedTokenCount, reusedRules: rules,
            reusedNodes: work.reusedNodeCount, reusedBindings: binding.reusedReferenceCount,
            invalidations: binding.dependencyInvalidationCount, diagnostics: analysis.parse.diagnostics.count)
    }
    private func prepare(_ snapshot: IncrementalParsing.SourceSnapshot, change: IncrementalParsing.SourceChange?,
        tokenizer: inout PL0IncrementalTokenizer) -> (PL0PreparedFrontend, UInt64) {
        let start = ContinuousClock.now
        let result = tokenizer.tokenize(snapshot, change: change)
        let time = elapsed(start)
        let prepared = PL0PreparedFrontend(sourceSnapshot: snapshot, change: change, lexed: result.lexed,
            languageKit: .bundled, lexingNanoseconds: time, lexMetrics: result.metrics)
        return (prepared, elapsed(start))
    }
    private func edit(_ before: IncrementalParsing.SourceSnapshot, scenario: Scenario) throws -> IncrementalParsing.SourceChange {
        let range = (before.text as NSString).range(of: scenario.needle, options: .backwards)
        return try IncrementalParsing.SourceEditBatch(baseRevision: before.revision, resultRevision: .init(1),
            replacements: [.init(range: .init(location: range.location, length: range.length), replacement: scenario.replacement)]).applying(to: before)
    }
    private func elapsed(_ start: ContinuousClock.Instant) -> UInt64 {
        let value = start.duration(to: .now).components
        return UInt64(max(0, value.seconds)) * 1_000_000_000 + UInt64(max(0, value.attoseconds / 1_000_000_000))
    }
}

import IncrementalParsing
import LanguageExperimentProtocol
import PL0Language
import Testing

@Suite("PL/0 compiled grammar identity")
struct GrammarArtifactIdentityTests {
    @Test(arguments: [UInt64(0), 42, UInt64.max])
    func preservesPublishedIdentityMetadata(_ revision: UInt64) throws {
        let source = PL0LanguageKit.bundled.artifact.source
        let id = "org.example.pl0.trial"
        let kit = try PL0LanguageKit.compile(source: source, revision: revision, artifactID: id)
        // Preserve the exact identity emitted before storage moved to compile:
        // source spelling, notation, algorithm and empty provenance included.
        let expected = try GrammarArtifactIdentity.sourceArtifact(id: id,
            languageID: "pl0", revision: revision, notation: "Workbench",
            source: source, normalForm: "BNF")
        #expect(kit.artifact.grammarIdentity == expected)
        #expect(kit.artifact.artifactID == expected.artifactID)
        #expect(kit.artifact.revision == expected.revision)
        #expect(kit.artifact.fingerprint == expected.fingerprint)
        #expect(kit.artifact.incrementalIdentity.id == id)
        #expect(kit.artifact.incrementalIdentity.revision == revision)
        #expect(kit.artifact.incrementalIdentity.fingerprint == expected.fingerprint)
        try kit.requireArtifact(expected)
        let rebuilt = try PL0LanguageKit.compile(source: source, revision: revision, artifactID: id)
        #expect(rebuilt == kit)
        for engine in ParserEngine.allCases {
            let frontend = PL0Frontend(engine: engine, languageKit: kit)
            let analysis = frontend.analyze(frontend.prepare(
                IncrementalParsing.SourceSnapshot(text: "var x; x:=1.")))
            #expect(analysis.parse.grammarArtifact == expected)
            #expect(analysis.prepared.grammarFingerprint == expected.fingerprint)
            #expect(analysis.semantics.grammarFingerprint == expected.fingerprint)
            #expect(analysis.parse.diagnostics.isEmpty)
        }
    }

    @Test(arguments: ["", " ", "\t\r\n"])
    func invalidArtifactIDsThrowDuringCompilation(_ id: String) {
        #expect(throws: ExperimentContractError.emptyField("grammar.artifactID")) {
            try PL0LanguageKit.compile(source: PL0LanguageKit.bundled.artifact.source,
                artifactID: id)
        }
    }

    @Test func identityGuardsKeepIDRevisionAndSourceDistinct() throws {
        let original = PL0LanguageKit.bundled
        let source = original.artifact.source
        let variants = [
            try PL0LanguageKit.compile(source: source, artifactID: "org.example.other.pl0"),
            try PL0LanguageKit.compile(source: source, revision: 2),
            try PL0LanguageKit.compile(source: source + "\n"),
        ]
        for variant in variants {
            #expect(variant.artifact.grammarIdentity != original.artifact.grammarIdentity)
            #expect(throws: PL0LanguageKitError.self) {
                try original.requireArtifact(variant.artifact.grammarIdentity)
            }
            #expect(throws: PL0LanguageKitError.self) {
                try variant.requireArtifact(original.artifact.grammarIdentity)
            }
            // Each definition still accepts its own identity; a mismatch must
            // not mutate the immutable artifact or replace any of its metadata.
            try variant.requireArtifact(variant.artifact.grammarIdentity)
        }
        #expect(variants[0].artifact.fingerprint == original.artifact.fingerprint)
        #expect(variants[1].artifact.fingerprint == original.artifact.fingerprint)
        #expect(variants[2].artifact.fingerprint != original.artifact.fingerprint)
    }
}

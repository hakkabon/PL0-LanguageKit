import Testing
@testable import PL0Language

struct GrammarCompilationAdoptionTests {
    @Test func retainsArtifactAndLanguageBindingPolicy() throws {
        let original = PL0LanguageKit.bundled.artifact
        let compiled = try PL0LanguageKit.compile(source: original.source)
        #expect(compiled.artifact == original)
        do {
            _ = try PL0LanguageKit.compile(source: original.source.replacingOccurrences(
                of: "keyword CALL = \"call\";", with: "keyword EXTRA = \"call\";"))
            Issue.record("Typed bindings must remain a PL/0 compilation requirement")
        } catch let error as PL0LanguageKitError {
            #expect(error == .typedBindingMismatch(missing: ["CALL"], unexpected: ["EXTRA"]))
        }
    }

    @Test func rejectsRecoveredGrammarThroughExistingKitError() {
        #expect(throws: PL0LanguageKitError.self) {
            try PL0LanguageKit.compile(source: "Start ::= ( ;")
        }
    }
}

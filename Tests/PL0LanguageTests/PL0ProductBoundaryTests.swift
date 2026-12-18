import PL0Language
import PL0Execution
import Testing

@Suite struct PL0ProductBoundaryTests {
    @Test func executionCapabilitiesRequireTheExecutionProvider() {
        let editing = PL0Provider().descriptor
        let executable = PL0ExecutableProvider().descriptor
        #expect(!editing.capabilities.contains(.compilation))
        #expect(!editing.capabilities.contains(.execution))
        #expect(executable.capabilities == editing.capabilities.union([.compilation, .execution]))
        #expect(executable.id == editing.id)
    }

    @Test func optionalCompilerUsesTheRetainedEditingAnalysis() async throws {
        let editing = PL0LanguageSession()
        let snapshot = SourceSnapshot(version: 1, text: "var x; begin x := 7 end.")
        let analysis = await editing.analyze(snapshot)
        let compiled = try await editing.compileArtifacts(snapshot)
        #expect(compiled.analysis.parse == analysis.parse)
        #expect(compiled.analysis.prepared.lexed.tokens == analysis.prepared.lexed.tokens)
        let result = try PL0VirtualMachine().run(compiled.program)
        #expect(result.globals.first { $0.name == "x" }?.value == 7)
    }
}

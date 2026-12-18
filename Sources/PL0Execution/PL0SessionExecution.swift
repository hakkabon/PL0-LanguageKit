import PL0Language

// Execution adds convenience to the editing session without making the core
// session retain a compiler or depend on Compiler's demonstration syntax.
extension PL0LanguageSession {
    public func compile(_ snapshot: SourceSnapshot) throws -> PL0Program {
        try compileArtifacts(snapshot).program
    }
    public func compileArtifacts(_ snapshot: SourceSnapshot) throws -> PL0CompilationArtifacts {
        try PL0Compiler(frontend: PL0Frontend(languageKit: languageKit))
            .compileArtifacts(analyze(snapshot))
    }
}

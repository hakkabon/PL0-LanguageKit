import PL0Language
import IncrementalParsing

// Execution adds convenience to the editing session without making the core
// session retain a compiler or depend on Compiler's demonstration syntax.
extension PL0LanguageSession {
    public func compile(_ snapshot: PL0Language.SourceSnapshot) throws -> PL0Program {
        try compileArtifacts(snapshot).program
    }
    public func compileArtifacts(_ snapshot: PL0Language.SourceSnapshot) throws -> PL0CompilationArtifacts {
        try PL0Compiler(frontend: PL0Frontend(languageKit: languageKit))
            .compileArtifacts(analyze(snapshot))
    }
    public func compile(_ snapshot: IncrementalParsing.SourceSnapshot,
                        change: SourceChange? = nil) throws -> PL0Program {
        try compileArtifacts(snapshot, change: change).program
    }
    public func compileArtifacts(_ snapshot: IncrementalParsing.SourceSnapshot,
                                 change: SourceChange? = nil) throws -> PL0CompilationArtifacts {
        try PL0Compiler(frontend: PL0Frontend(languageKit: languageKit))
            .compileArtifacts(analyze(snapshot, change: change))
    }

}

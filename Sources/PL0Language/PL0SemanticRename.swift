import IncrementalParsing
import LanguageTooling

/// Rename is an explicit, infrequent operation: verify its proposed source with
/// the existing language pipeline before publishing edits. Comparing declaration
/// locations, not newly allocated token IDs, detects silent lexical capture.
enum PL0SemanticRename {
    static func edits(analysis: PL0Analysis, offset: Int, newName: String,
                      languageKit: PL0LanguageKit) async throws -> [ToolingTextEdit] {
        let index = analysis.semantics.toolingIndex
        guard let symbol = index.symbol(at: offset) else { throw ToolingRenameError("No bound PL/0 symbol at this position") }
        let lexical = PL0Lexer(languageKit: languageKit).tokenize(IncrementalParsing.SourceSnapshot(text: newName, revision: .init(1)))
        let significant = lexical.tokens.filter { $0.kind != .endOfFile }
        guard lexical.diagnostics.isEmpty, significant.count == 1,
              significant[0].kind == .identifier, significant[0].lexeme == newName else {
            throw ToolingRenameError("The new name must be a PL/0 identifier, not a keyword")
        }
        guard analysis.parse.diagnostics.isEmpty, analysis.semantics.diagnostics.isEmpty else {
            throw ToolingRenameError("Resolve PL/0 syntax and binding errors before renaming")
        }
        let edits = index.renameEdits(symbolID: symbol.id, to: newName).sorted { $0.range.location < $1.range.location }
        // Preview revisions are independent of the live document revision.
        let baseline = IncrementalParsing.SourceSnapshot(text: analysis.prepared.sourceSnapshot.text)
        let batch = SourceEditBatch(baseRevision: baseline.revision,
            replacements: edits.reversed().map { .init(range: $0.range, replacement: $0.replacement) })
        guard let change = try? batch.applying(to: baseline) else {
            throw ToolingRenameError("The rename does not form valid source edits")
        }
        let verifier = PL0LanguageSession(languageKit: languageKit)
        let result = await verifier.analyze(change.after)
        guard result.parse.diagnostics.isEmpty, result.semantics.diagnostics.isEmpty else {
            throw ToolingRenameError("The new name conflicts with an existing declaration or binding")
        }
        let references = Dictionary(uniqueKeysWithValues: result.semantics.references.map { ($0.range.location, $0) })
        for reference in analysis.semantics.references {
            guard let before = analysis.semantics.symbol(id: reference.symbolID),
                  let afterReference = references[change.newOffset(forOldOffset: reference.range.location)],
                  let after = result.semantics.symbol(id: afterReference.symbolID),
                  after.declarationRange.location == change.newOffset(forOldOffset: before.declarationRange.location) else {
                throw ToolingRenameError("The new name would capture or shadow another binding")
            }
        }
        return edits
    }
}

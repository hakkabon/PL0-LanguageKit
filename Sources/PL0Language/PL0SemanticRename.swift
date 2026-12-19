import Foundation
import IncrementalParsing
import LanguageTooling

/// Rename is an explicit, infrequent operation: verify its proposed source with
/// the existing language pipeline before publishing edits. Comparing declaration
/// locations, not newly allocated token IDs, detects silent lexical capture.
enum PL0SemanticRename {
    static func edits(source: String, analysis: PL0Analysis, offset: Int, newName: String,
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
        var candidate = source as NSString
        for edit in edits.reversed() {
            candidate = candidate.replacingCharacters(in: NSRange(location: edit.range.location, length: edit.range.length),
                                                       with: edit.replacement) as NSString
        }
        let verifier = PL0LanguageSession(languageKit: languageKit)
        let result = await verifier.analyze(IncrementalParsing.SourceSnapshot(text: candidate as String, revision: .init(1)))
        guard result.parse.diagnostics.isEmpty, result.semantics.diagnostics.isEmpty else {
            throw ToolingRenameError("The new name conflicts with an existing declaration or binding")
        }
        func relocated(_ offset: Int) -> Int {
            offset + edits.filter { $0.range.upperBound <= offset }.reduce(0) {
                $0 + $1.replacement.utf16.count - $1.range.length
            }
        }
        let references = Dictionary(uniqueKeysWithValues: result.semantics.references.map { ($0.range.location, $0) })
        for reference in analysis.semantics.references {
            guard let before = analysis.semantics.symbol(id: reference.symbolID),
                  let afterReference = references[relocated(reference.range.location)],
                  let after = result.semantics.symbol(id: afterReference.symbolID),
                  after.declarationRange.location == relocated(before.declarationRange.location) else {
                throw ToolingRenameError("The new name would capture or shadow another binding")
            }
        }
        return edits
    }
}

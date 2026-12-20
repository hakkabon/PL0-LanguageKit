import Foundation
import LanguageTooling
import PL0Language
import Testing

struct PL0KeywordSpellingsTests {
    private let bundled = ["begin", "call", "const", "do", "end", "if", "odd", "procedure", "then", "var", "while"]

    @Test func bundledSpellingsAreStableAndRecompilationPreservesIdentity() throws {
        let kit = PL0LanguageKit.bundled
        #expect(kit.keywordSpellings == bundled)
        let recompiled = try PL0LanguageKit.compile(source: kit.artifact.source)
        #expect(recompiled == kit)
        #expect(recompiled.artifact == kit.artifact)
        #expect(recompiled.artifact.grammarIdentity == kit.artifact.grammarIdentity)
    }

    @Test func customKeywordDrivesCompletionAndLexicalClassification() async throws {
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "keyword CALL = \"call\";", with: "keyword CALL = \"invoke\";")
        let kit = try PL0LanguageKit.compile(source: source, revision: 2)
        let expected = bundled.filter { $0 != "call" } + ["invoke"]
        #expect(kit.keywordSpellings == expected.sorted())
        let session = PL0ProviderSession(languageKit: kit)
        _ = try await session.analyze(.init(text: ".", revision: .init(1)), change: nil)
        let completions = try await session.completions(at: .init(line: 0, character: 0))
        #expect(completions.filter { $0.kind == .keyword }.map(\.label) == expected.sorted())
        #expect(completions.filter { $0.kind == .keyword }.allSatisfy { $0.insertText == $0.label })
        let lexed = PL0Lexer(languageKit: kit).tokenize(SourceSnapshot(version: 1, text: "invoke p."))
        #expect(lexed.tokens.map(\.kind) == [.call, .identifier, .period, .endOfFile])
        #expect(lexed.diagnostics.isEmpty)
    }

    @Test func preservesLowercasingDeduplicationAndOperatorExclusion() throws {
        // Completion historically normalizes alphabetic literals to lowercase,
        // independently of the scanner's case-sensitive recognition policy.
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "keyword CALL = \"call\";", with: "keyword CALL = \"BEGIN\";")
        let kit = try PL0LanguageKit.compile(source: source)
        #expect(kit.keywordSpellings == bundled.filter { $0 != "call" })
        let lexed = PL0Lexer(languageKit: kit).tokenize(SourceSnapshot(version: 1, text: "BEGIN p := 1 + 2."))
        #expect(lexed.tokens.map(\.kind) == [.call, .identifier, .assign, .number, .plus, .number, .period, .endOfFile])
        #expect(lexed.diagnostics.isEmpty)
    }
}

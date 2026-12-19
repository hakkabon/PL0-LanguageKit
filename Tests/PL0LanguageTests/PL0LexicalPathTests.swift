import Foundation
import IncrementalParsing
import Testing
@testable import PL0Language

@Suite("PL/0 unified lexical path")
struct PL0LexicalPathTests {
    @Test func coldScanPreservesUTF16PositionsTriviaAndIdentities() {
        // Explicit expectations remain an independent oracle when the batch and
        // incremental facades share an implementation. The emoji occupies two
        // UTF-16 units; CRLF advances one source line.
        let snapshot = IncrementalParsing.SourceSnapshot(text: "😀\r\nvar x.", revision: .init(7))
        let lexed = PL0Lexer().tokenize(snapshot)
        #expect(lexed.tokens.map(\.kind) == [.invalid, .varKeyword, .identifier, .period, .endOfFile])
        #expect(lexed.tokens.map(\.lexeme) == ["😀", "var", "x", ".", ""])
        #expect(lexed.tokens.map(\.range) == [
            SourceRange(location: 0, length: 2), SourceRange(location: 4, length: 3),
            SourceRange(location: 8, length: 1), SourceRange(location: 9, length: 1),
            SourceRange(location: 10, length: 0)])
        #expect(lexed.tokens.map(\.location) == [
            SourceLocation(offset: 0, line: 1, column: 1),
            SourceLocation(offset: 4, line: 2, column: 1),
            SourceLocation(offset: 8, line: 2, column: 5),
            SourceLocation(offset: 9, line: 2, column: 6),
            SourceLocation(offset: 10, line: 2, column: 7)])
        #expect(lexed.tokens.map(\.id) == [
            "v7:invalid:0:0", "v7:4:2", "v7:8:4", "v7:9:5", "v7:10:eof"])
        #expect(lexed.losslessTokens.map(\.kind) == [
            .token(.invalid), .trivia(.whitespace), .token(.varKeyword),
            .trivia(.whitespace), .token(.identifier), .token(.period)])
        #expect(lexed.losslessTokens.map(\.lexeme) == ["😀", "\r\n", "var", " ", "x", "."])
        #expect(lexed.losslessTokens.map(\.lexeme).joined() == snapshot.text)
        #expect(lexed.diagnostics.map(\.message) == ["Unexpected character '😀'"])
        #expect(lexed.diagnostics.map(\.range) == [SourceRange(location: 0, length: 2)])

        let legacy = PL0Lexer().tokenize(PL0Language.SourceSnapshot(version: 7, text: snapshot.text))
        #expect(legacy.tokens == lexed.tokens)
        #expect(legacy.losslessTokens == lexed.losslessTokens)
    }

    @Test func unterminatedCommentRetainsPL0DiagnosticAndLosslessBody() {
        let lexed = PL0Lexer().tokenize(PL0Language.SourceSnapshot(version: 8, text: "/* 😀"))
        #expect(lexed.tokens.map(\.kind) == [.endOfFile])
        #expect(lexed.tokens.first?.id == "v8:5:eof")
        #expect(lexed.losslessTokens.map(\.kind) == [.trivia(.blockComment)])
        #expect(lexed.losslessTokens.map(\.lexeme) == ["/* 😀"])
        #expect(lexed.diagnostics.map(\.message) == ["Unterminated block comment"])
        #expect(lexed.diagnostics.map(\.range) == [SourceRange(location: 0, length: 5)])
    }

    @Test func batchCallsAreIndependentFullScans() {
        let lexer = PL0Lexer()
        let empty = lexer.tokenize(PL0Language.SourceSnapshot(version: 9, text: ""))
        #expect(empty.tokens.map(\.kind) == [.endOfFile])
        #expect(empty.tokens.first?.id == "v9:0:eof")
        #expect(empty.losslessTokens.isEmpty)
        #expect(empty.diagnostics.isEmpty)
        let first = lexer.tokenize(PL0Language.SourceSnapshot(version: 9, text: "x."))
        _ = lexer.tokenize(PL0Language.SourceSnapshot(version: 10, text: "y."))
        let repeated = lexer.tokenize(PL0Language.SourceSnapshot(version: 9, text: "x."))
        #expect(repeated.tokens == first.tokens)
        #expect(repeated.losslessTokens == first.losslessTokens)
    }

    @Test func customGrammarUsesTheSameColdProjection() throws {
        let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "keyword CALL = \"call\";", with: "keyword CALL = \"invoke\";")
        let kit = try PL0LanguageKit.compile(source: source, revision: 2)
        let snapshot = IncrementalParsing.SourceSnapshot(text: "invoke p.", revision: .init(11))
        let batch = PL0Lexer(languageKit: kit).tokenize(snapshot)
        var tokenizer = PL0IncrementalTokenizer(languageKit: kit)
        let cold = tokenizer.tokenize(snapshot)
        #expect(!cold.metrics.incremental)
        #expect(batch.tokens.map(\.kind) == [.call, .identifier, .period, .endOfFile])
        #expect(batch.tokens == cold.lexed.tokens)
        #expect(batch.losslessTokens == cold.lexed.losslessTokens)
        #expect(batch.diagnostics.isEmpty)
    }
}

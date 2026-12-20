import Foundation
import Testing
@testable import PL0Language

struct PL0TypedTokenStreamTests {
    @Test func preservesNamesSourceRangesEOFAndLegacySourceFallback() throws {
        let source = "/*😀*/\r\nvar x."
        let lexed = PL0Lexer().tokenize(SourceSnapshot(version: 1, text: source))
        let stream = try PL0EcosystemTokenStream(.init(tokens: lexed.tokens,
            lexicalDiagnostics: lexed.diagnostics, source: source))
        #expect(stream.source == source)
        #expect(stream.tokens == lexed.tokens.filter { $0.kind != .endOfFile })
        #expect(stream.count == 3)
        let terminals = try (0..<stream.count).map { try stream.terminal(at: $0) }
        #expect(terminals.map { item in
            if case .string(let name) = item.terminal { return name }
            return "unexpected"
        } == ["VAR", "IDENTIFIER", "PERIOD"])
        #expect(terminals.map { NSRange($0.range, in: source).location } == stream.tokens.map { $0.range.location })
        let legacy = try PL0EcosystemTokenStream(.init(tokens: lexed.tokens, lexicalDiagnostics: []))
        #expect(try (0..<legacy.count).map { String(legacy.source[(try legacy.terminal(at: $0)).range]) }
            == ["var", "x", "."])
    }

    @Test func preservesDeferredInvalidTokenPolicyAndEmptyInput() throws {
        let lexed = PL0Lexer().tokenize(SourceSnapshot(version: 1, text: "😀."))
        let stream = try PL0EcosystemTokenStream(.init(tokens: lexed.tokens,
            lexicalDiagnostics: lexed.diagnostics, source: "😀."))
        #expect(throws: (any Error).self) { try stream.terminal(at: 0) }
        #expect(String("😀."[(try stream.terminal(at: 1)).range]) == ".")
        let empty = PL0Lexer().tokenize(SourceSnapshot(version: 1, text: ""))
        #expect(try PL0EcosystemTokenStream(.init(tokens: empty.tokens, lexicalDiagnostics: [], source: "")).count == 0)
    }

    @Test func rejectsAnEarlierMalformedSpanEvenWhenTheLastEndFits() {
        let tokens = [
            PL0Token(kind: .identifier, lexeme: "bad", range: .init(location: 0, length: 1),
                     location: .init(offset: 0, line: 1, column: 1)),
            PL0Token(kind: .identifier, lexeme: "x", range: .init(location: 2, length: 1),
                     location: .init(offset: 2, line: 1, column: 3))]
        #expect(throws: (any Error).self) {
            try PL0EcosystemTokenStream(.init(tokens: tokens, lexicalDiagnostics: [], source: "😀x"))
        }
    }
}

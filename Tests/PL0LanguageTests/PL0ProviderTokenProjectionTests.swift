import Foundation
import IncrementalParsing
import LanguageTooling
import Testing
@testable import PL0Language

struct PL0ProviderTokenProjectionTests {
    private struct EncodedToken: Equatable {
        let line: Int
        let character: Int
        let length: Int
        let type: ToolingSemanticTokenType
        let declaration: Bool
    }

    // Decode the public five-integer LSP payload, rather than testing an
    // implementation helper. This catches dropped aliases and modifier bits.
    private func decoded(_ result: ToolingSemanticTokensResult) throws -> [EncodedToken] {
        #expect(result.data.count.isMultiple(of: 5))
        var line = 0, character = 0
        return try stride(from: 0, to: result.data.count, by: 5).map { i in
            line += result.data[i]
            character = result.data[i] == 0 ? character + result.data[i + 1] : result.data[i + 1]
            let typeIndex = result.data[i + 3]
            let legend = ToolingSemanticTokenType.allCases
            #expect(legend.indices.contains(typeIndex))
            let type = try #require(legend.indices.contains(typeIndex) ? legend[typeIndex] : nil)
            return EncodedToken(line: line, character: character, length: result.data[i + 2],
                                type: type, declaration: result.data[i + 4] == 1)
        }
    }

    @Test func commentsUseUTF16SingleLineLSPRangesAndLosslessProviderRanges() async throws {
        let source = "var x;\r\n/* first 😀\r\nsecond */\r\nbegin x := 1 end. // tail 😀"
        let session = PL0ProviderSession()
        let analysis = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        #expect(analysis.diagnostics.isEmpty)
        let comments = analysis.tokens.filter { $0.classification == "comment" }
        let text = source as NSString
        #expect(comments.map { text.substring(with: NSRange(location: $0.range.location, length: $0.range.length)) }
            == ["/* first 😀\r\nsecond */", "// tail 😀"])
        let encoded = try await session.semanticTokens()
        let tokens = try decoded(encoded)
        #expect(tokens.filter { $0.type == .comment } == [
            EncodedToken(line: 1, character: 0, length: 11, type: .comment, declaration: false),
            EncodedToken(line: 2, character: 0, length: 9, type: .comment, declaration: false),
            EncodedToken(line: 3, character: 18, length: 10, type: .comment, declaration: false)])
        for pair in zip(tokens, tokens.dropFirst()) where pair.0.line == pair.1.line {
            #expect(pair.0.character + pair.0.length <= pair.1.character)
        }
    }

    @Test func symbolAliasesAndDeclarationModifiersRemainCompatible() async throws {
        let source = "const limit = 2; var x; procedure p; begin x := limit end; begin call p end."
        let session = PL0ProviderSession()
        let analysis = try await session.analyze(.init(text: source, revision: .init(3)), change: nil)
        #expect(analysis.diagnostics.isEmpty)
        let symbols = analysis.tokens.filter { $0.classification.hasPrefix("symbol.") }
        #expect(symbols.map(\.classification) == ["symbol.constant", "symbol.variable", "symbol.procedure",
                                                  "symbol.variable", "symbol.constant", "symbol.procedure"])
        #expect(symbols.map { $0.modifiers.contains("declaration") } == [true, true, true, false, false, false])
        let encoded = try await session.semanticTokens()
        #expect(encoded.resultID == "pl0:3:\(PL0LanguageKit.bundled.artifact.fingerprint)")
        let tokens = try decoded(encoded).filter { [.constant, .variable, .function].contains($0.type) }
        #expect(tokens.map(\.type) == [.constant, .variable, .function, .variable, .constant, .function])
        #expect(tokens.map(\.declaration) == [true, true, true, false, false, false])
        #expect(tokens.map { (source as NSString).substring(with: NSRange(location: $0.character, length: $0.length)) }
            == ["limit", "x", "p", "x", "limit", "p"])
    }

    @Test func brokenAndRestoredCommentsMatchFreshAnalysis() async throws {
        var snapshot = IncrementalParsing.SourceSnapshot(
            text: "var x; /* first 😀\r\nsecond */ begin x := 1 end.", revision: .init(1))
        let offset = (snapshot.text as NSString).range(of: "*/").location
        let session = PL0ProviderSession()
        var previous = try await session.analyze(snapshot, change: nil)
        var previousEncoded = try await session.semanticTokens()
        for replacement in ["", "*/"] {
            let change = try SourceEditBatch(baseRevision: snapshot.revision, replacements: [
                .init(range: .init(location: offset, length: replacement.isEmpty ? 2 : 0), replacement: replacement)
            ]).applying(to: snapshot)
            let warm = try await session.analyze(change.after, change: change)
            let warmEncoded = try await session.semanticTokens()
            let fresh = PL0ProviderSession()
            let clean = try await fresh.analyze(change.after, change: nil)
            let freshEncoded = try await fresh.semanticTokens()
            #expect(warm.tokens == clean.tokens)
            #expect(warm.tokens != previous.tokens)
            #expect(warmEncoded.data != previousEncoded.data)
            #expect(warmEncoded == freshEncoded)
            #expect(warm.tokens.filter { $0.classification == "comment" }.count == 1)
            let commentPieces = try decoded(warmEncoded).filter { $0.type == .comment }
            #expect(commentPieces.count == 2)
            #expect(warm.diagnostics.contains { $0.message == "Unterminated block comment" } == replacement.isEmpty)
            previous = warm
            previousEncoded = warmEncoded
            snapshot = change.after
        }
    }
}

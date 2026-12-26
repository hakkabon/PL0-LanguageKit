import Foundation
import IncrementalParsing
@testable import PL0Language
import Testing

@Suite("PL/0 highlighting from finalized binding facts")
struct SemanticHighlightingFactsTests {
    struct Fixture: Sendable {
        let source: String
        let availability: PL0SyntaxAvailability
        let symbols: [String]
    }
    static let fixtures = [
        Fixture(source: "const n=1; var x,x; procedure p; x:=n; begin call x; x:=p; x:=missing end.",
            availability: .complete,
            symbols: ["n:constant:declaration", "x:variable:declaration", "p:procedure:declaration",
                      "x:variable:use", "n:constant:use", "x:variable:use", "x:variable:use",
                      "p:procedure:use", "x:variable:use"]),
        Fixture(source: "var x; procedure p; const x=1; begin call p; x:=x end; begin x:=0; call p end.",
            availability: .complete,
            symbols: ["x:variable:declaration", "p:procedure:declaration", "x:constant:declaration",
                      "p:procedure:use", "x:constant:use", "x:constant:use", "x:variable:use", "p:procedure:use"]),
        Fixture(source: "/*😀*/\r\nvar x; begin x:=; x:=x+1 end.", availability: .partial,
            symbols: ["x:variable:declaration", "x:variable:use", "x:variable:use", "x:variable:use"]),
        Fixture(source: "var x; begin :=x+1; x:=2 end.", availability: .partial,
            symbols: ["x:variable:declaration", "x:variable:use", "x:variable:use"]),
        Fixture(source: "var x; begin x:=", availability: .diagnosticsOnly, symbols: []),
    ]

    @Test(arguments: fixtures)
    func errorsAndHolesKeepTheirExistingClassifications(_ fixture: Fixture) {
        let analysis = PL0Frontend().analyze(PL0Frontend().prepare(
            IncrementalParsing.SourceSnapshot(text: fixture.source)))
        #expect(analysis.parse.syntaxAvailability == fixture.availability)
        // Explicit authored expectations protect against warm and fresh paths
        // accidentally agreeing on a lost declaration, use or modifier.
        let symbols = analysis.semantics.semanticTokens.compactMap { token -> String? in
            guard case .symbol = token.classification else { return nil }
            return label(token, in: fixture.source)
        }
        #expect(symbols == fixture.symbols)
        let bindingHighlights = analysis.semantics.bindingHighlights
        #expect(bindingHighlights.allSatisfy {
            if case .symbol = $0.classification { return true }
            return false
        })
        #expect(bindingHighlights.sorted { $0.range.location < $1.range.location }
            .map { label($0, in: fixture.source) } == fixture.symbols)
        #expect(analysis.semantics.semanticTokens.map(\.range.location)
            == analysis.semantics.semanticTokens.map(\.range.location).sorted())
    }

    @Test func lexicalClassesAndDeclarationModifiersRemainPubliclyCompatible() {
        let source = "var x; x:=1."
        let frontend = PL0Frontend()
        let analysis = frontend.analyze(frontend.prepare(IncrementalParsing.SourceSnapshot(text: source)))
        #expect(analysis.semantics.semanticTokens.map { label($0, in: source) } == [
            "var:keyword:use", "x:variable:declaration", "x:variable:use",
            ":=:operator:use", "1:number:use"])
    }

    @Test func reusedAndInvalidatedBindingsMatchFreshHighlighting() async throws {
        var snapshot = IncrementalParsing.SourceSnapshot(text: "var x; begin x:=missing; x:=x+1 end.")
        let session = PL0LanguageSession()
        _ = await session.analyze(snapshot)
        for (needle, replacement) in [("1", "2"), ("missing", "x"), ("var x;", "const x=1;")] {
            let range = (snapshot.text as NSString).range(of: needle)
            let change = try SourceEditBatch(baseRevision: snapshot.revision, replacements: [
                .init(range: .init(location: range.location, length: range.length), replacement: replacement)
            ]).applying(to: snapshot)
            let warm = await session.analyze(change.after, change: change)
            // Share the same lexical input: fresh token IDs intentionally differ
            // from IDs retained by an incremental lexer across revisions.
            let fresh = PL0Frontend().analyze(warm.prepared)
            #expect(warm.semantics.semanticTokens == fresh.semantics.semanticTokens)
            #expect(warm.semantics.diagnostics == fresh.semantics.diagnostics)
            #expect(warm.semantics.toolingIndex == fresh.semantics.toolingIndex)
            #expect(warm.semantics.reuseMetrics.incremental)
            if needle == "1" {
                #expect(warm.semantics.reuseMetrics.reusedReferenceCount > 0)
            }
            if needle == "var x;" {
                #expect(warm.semantics.reuseMetrics.dependencyInvalidationCount > 0)
                #expect(warm.semantics.semanticTokens.allSatisfy {
                    if case .symbol(let kind) = $0.classification { return kind == .constant }
                    return true
                })
            }
            snapshot = change.after
        }
    }

    private func label(_ token: PL0SemanticToken, in source: String) -> String {
        let classification: String
        switch token.classification {
        case .keyword: classification = "keyword"
        case .number: classification = "number"
        case .operatorToken: classification = "operator"
        case .symbol(let kind): classification = kind.rawValue
        }
        let text = (source as NSString).substring(with: NSRange(
            location: token.range.location, length: token.range.length))
        return "\(text):\(classification):\(token.isDeclaration ? "declaration" : "use")"
    }
}

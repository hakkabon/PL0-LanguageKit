import Foundation
import LanguageTooling
import PL0Language
import Testing

@Suite("PL/0 shared semantic queries")
struct SemanticQueryIndexTests {
    @Test(arguments: ParserEngine.allCases)
    func typedQueriesPreserveScopeOrderAndCompilerFacts(engine: ParserEngine) throws {
        let source = "const limit = 3; var x; procedure p; var x; begin x := limit; call p end; begin x := 0; call p end."
        let frontend = PL0Frontend(engine: engine)
        let prepared = frontend.prepare(.init(version: 1, text: source))
        let model = PL0SemanticAnalyzer().analyze(prepared, parse: frontend.parse(prepared))
        #expect(model.diagnostics.isEmpty)
        let index = model.toolingIndex
        for offset in 0...source.utf16.count {
            #expect(model.visibleSymbols(at: offset).map(\.id)
                == index.visibleSymbols(at: offset).map { $0.id.rawValue })
        }
        for symbol in model.symbols {
            #expect(model.symbol(id: symbol.id) == symbol)
            #expect(model.declaration(referencedAt: symbol.declarationRange.location) == nil)
            #expect(index.symbol(at: symbol.declarationRange.location)?.id.rawValue == symbol.id)
        }
        for reference in model.references {
            let expected = try #require(model.symbol(id: reference.symbolID))
            #expect(model.declaration(referencedAt: reference.range.location) == expected)
            #expect(model.declaration(referencedAt: reference.range.end) == expected)
        }
        let inner = (source as NSString).range(of: "x := limit").location
        #expect(model.declaration(referencedAt: inner)?.lexicalLevel == 1)
        #expect(model.declaration(referencedAt: inner)?.slot == 0)
        #expect(model.symbols.first { $0.name == "limit" }?.constantValue == 3)
        #expect(model.symbol(id: "unknown") == nil)
    }

    @Test func laterAnalysisCannotChangeARetainedIndex() async throws {
        let session = PL0LanguageSession()
        let first = await session.analyze(.init(version: 1, text: "var x; begin x := 1 end."))
        let saved = first.semantics.toolingIndex
        let second = await session.analyze(.init(version: 2, text: "\nvar y; begin y := 1 end."))
        #expect(first.semantics.toolingIndex == saved)
        #expect(saved.symbols.map(\.name) == ["x"])
        #expect(second.semantics.toolingIndex.symbols.map(\.name) == ["y"])
        #expect(saved.references.first?.range != second.semantics.toolingIndex.references.first?.range)
        #expect(first.semantics.declaration(referencedAt: 13)?.name == "x")
        #expect(second.semantics.declaration(referencedAt: 14)?.name == "y")
    }
}

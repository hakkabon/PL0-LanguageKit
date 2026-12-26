import Grammar
import Testing
@testable import PL0Language

struct TokenNameGrammarAdoptionTests {
    @Test func legacyTypedViewsAndRuntimeKeepTheirProductionIdentity() throws {
        for start in ["Program", "Block"] {
            let source = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
                of: "> Program", with: "> \(start)")
            let artifact = try PL0LanguageKit.compile(source: source).artifact
            let legacy = artifact.productions
            #expect(legacy.map(\.id) == legacy.enumerated().map { "p\($0.offset):\($0.element.lhs)" })
            // Frozen pre-extraction conversion verifies the public typed view
            // and the engine path independently agree, including nullable RHSs.
            let expected = legacy.map { production in
                Production(goal: NonTerminal(name: production.lhs), rule: production.rhs.map {
                    switch $0 {
                    case .terminal(let name, let kind):
                        #expect(kind.grammarName == name)
                        return Symbol.terminal(Terminal(string: name))
                    case .nonterminal(let name): return .nonTerminal(NonTerminal(name: name))
                    }
                })
            }
            #expect(pl0EcosystemGrammar(artifact).productions == expected)
            #expect(pl0EcosystemGrammar(artifact).start.name == start)
            #expect(artifact.tokenGrammar.productions.count == legacy.count)
            #expect(legacy.contains { $0.rhs.isEmpty })
        }
    }
}

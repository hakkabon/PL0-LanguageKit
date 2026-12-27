import Grammar
import Testing
@testable import PL0Language

@Test func declaredRecoveryTerminalsRoundTripThroughTypedLookup() throws {
    let definitions = PL0LanguageKit.bundled.artifact.tokenDefinitions
    #expect(Set(definitions.map(\.kind)) == Set(PL0TokenKind.allCases.filter {
        $0 != .endOfFile && $0 != .invalid
    }))
    for definition in definitions {
        #expect(definition.kind.grammarName == definition.name)
        #expect(PL0TokenKind(grammarName: definition.name) == definition.kind)
        #expect(try PL0RecoveryProjection.kind(Terminal(string: definition.name)) == definition.kind)
    }
}

@Test func recoveryPreservesSentinelsAndRejectsUnknownTerminals() throws {
    for (name, kind): (String, PL0TokenKind) in [("ENDOFFILE", .endOfFile), ("INVALID", .invalid)] {
        #expect(PL0TokenKind(grammarName: name) == nil)
        #expect(try PL0RecoveryProjection.kind(Terminal(string: name)) == kind)
    }
    for terminal in [Terminal(string: "UNKNOWN"), Terminal(string: "identifier"),
                     Terminal(list: ["IDENTIFIER"])] {
        #expect(throws: PL0GrammarParserError.unsupportedTerminal(terminal.description)) {
            try PL0RecoveryProjection.kind(terminal)
        }
    }
}

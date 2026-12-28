import Foundation
import IncrementalParsing
import LanguageToolingLSP
import Testing
@testable import PL0Language

@Suite("PL/0 concrete recovery edits")
struct ConcreteRecoveryEditTests {
    static let sources = [
        "var x begin x:=1 end.",
        "var x; begin if x=0 x:=1 end.",
        "var x; begin while x<1 x:=x+1 end.",
        "var x; begin x:=1",
        "var x; begin begin x:=1 ",
        "/*😀*/\r\nvar x; begin x:=1",
        "var x; begin 7; x:=1 end.",
    ]

    @Test(arguments: sources)
    func concreteRepairsPreserveNativeEvidenceAndFixTheSource(_ source: String) async throws {
        let snapshot = IncrementalParsing.SourceSnapshot(text: source)
        let frontend = PL0Frontend()
        let native = frontend.analyze(frontend.prepare(snapshot)).parse
        let provider = PL0ProviderSession()
        let published = try await provider.analyze(snapshot, change: nil)
        #expect(native.syntaxAvailability == .complete)
        #expect(!published.recoveryEdits.isEmpty)
        #expect(published.recoveryEdits.count == native.recovery.events.count)
        for (fix, event) in zip(published.recoveryEdits, native.recovery.events) {
            #expect(fix.range == event.action.range)
            #expect(fix.cost == event.cost)
            // The shared provider contract already canonicalizes this list.
            #expect(fix.expected == Array(Set(event.expected.map(\.displayName))).sorted())
            let id = try #require(fix.diagnosticID)
            #expect(published.diagnostics.contains { $0.id == id })
            switch event.action {
            case .insert:
                guard case .replace = fix.action else {
                    Issue.record("Insertions must carry concrete source text")
                    continue
                }
            case .delete:
                guard case .delete = fix.action else {
                    Issue.record("Deletions must retain their original source ranges")
                    continue
                }
            }
        }
        let repaired = try apply(published.recoveryEdits, to: source)
        let fresh = frontend.analyze(frontend.prepare(IncrementalParsing.SourceSnapshot(text: repaired)))
        #expect(fresh.parse.syntaxAvailability == .complete)
        #expect(fresh.parse.diagnostics.isEmpty)
        #expect(fresh.semantics.diagnostics.isEmpty)
        #expect(fresh.parse.recovery.events.isEmpty)
    }

    @Test(arguments: ["THEN", "END"])
    func activeGrammarSpellingsReachProviderAndLSP(_ name: String) async throws {
        let old = name.lowercased()
        let spelling = name == "THEN" ? "when" : "finish"
        let grammar = PL0LanguageKit.bundled.artifact.source.replacingOccurrences(
            of: "keyword \(name) = \"\(old)\";", with: "keyword \(name) = \"\(spelling)\";")
        let kit = try PL0LanguageKit.compile(source: grammar, revision: 2)
        let source = name == "THEN" ? "var x; if x=0 x:=1." : "var x; begin x:=1"
        let provider = PL0ProviderSession(languageKit: kit)
        let published = try await provider.analyze(.init(text: source), change: nil)
        let fixes = published.recoveryEdits
        #expect(fixes.contains { PL0Provider.recoveryReplacement(for: $0.action)?.contains(spelling) == true })
        let repaired = try apply(fixes, to: source)
        let frontend = PL0Frontend(languageKit: kit)
        let checked = frontend.analyze(frontend.prepare(IncrementalParsing.SourceSnapshot(text: repaired)))
        #expect(checked.parse.diagnostics.isEmpty && checked.semantics.diagnostics.isEmpty)

        // Exercise the shared wire conversion with the real published actions
        // and the unchanged CLI callback, including diagnostic links and version.
        let actions = LSPCodeActions.quickFixes(uri: "untitled:pl0", version: 7, source: source,
            diagnostics: published.diagnostics, repairs: fixes,
            requested: .init(location: 0, length: source.utf16.count), diagnosticSource: "pl0",
            replacement: PL0Provider.recoveryReplacement)
        #expect(actions.count == fixes.count)
        let texts = try actions.map { action -> String in
            let edit = try #require(action["edit"] as? [String: Any])
            let documents = try #require(edit["documentChanges"] as? [[String: Any]])
            let document = try #require(documents.first)
            #expect((document["textDocument"] as? [String: Any])?["version"] as? Int == 7)
            let edits = try #require(document["edits"] as? [[String: Any]])
            return try #require(edits.first?["newText"] as? String)
        }
        #expect(texts.contains { $0.contains(spelling) })
    }

    @Test func categoriesAndInvalidUTF16BoundariesNeverBecomeConcreteFixes() {
        let bad: [PL0Language.RecoveryAction] = [.insert(kind: .identifier, at: 0), .insert(kind: .number, at: 0),
            .insert(kind: .semicolon, at: 1), .insert(kind: .end, at: -1), .insert(kind: .end, at: 3),
            .delete(token: .init(kind: .invalid, lexeme: "", range: .init(location: 1, length: 1),
                                location: .init(offset: 1, line: 1, column: 2)))]
        #expect(PL0RecoveryProjection.providerEdits(events(bad), source: "😀", languageKit: .bundled).isEmpty)
        #expect(PL0Provider.recoveryReplacement(for: .insert(terminal: "identifier", atUTF16Offset: 0)) == nil)
        #expect(PL0Provider.recoveryReplacement(for: .insert(terminal: "number", atUTF16Offset: 0)) == nil)
        #expect(PL0Provider.recoveryReplacement(for: .insert(terminal: "'semicolon'", atUTF16Offset: 0)) == ";")
    }

    @Test func wordSpacingProtectsIndividualAndColocatedInsertions() throws {
        let source = "var x; begin begin x:=1 "
        let edits = PL0RecoveryProjection.providerEdits(events([
            .insert(kind: .end, at: source.utf16.count), .insert(kind: .end, at: source.utf16.count),
            .insert(kind: .period, at: source.utf16.count)]), source: source, languageKit: .bundled)
        #expect(edits.compactMap { PL0Provider.recoveryReplacement(for: $0.action) } == [" end ", " end ", "."])
        let repaired = try apply(edits, to: source)
        #expect(PL0Frontend().parse(.init(version: 1, text: repaired)).diagnostics.isEmpty)
        let adjacent = PL0RecoveryProjection.providerEdits(events([.insert(kind: .then, at: 1)]),
            source: "0_x", languageKit: .bundled)
        #expect(adjacent.compactMap { PL0Provider.recoveryReplacement(for: $0.action) } == [" then "])
    }

    @Test func concreteRepairsUseActiveLiteralSpellingsWhileLegacyHookUsesBundledGrammar() throws {
        let grammar = PL0LanguageKit.bundled.artifact.source
        let literal = try PL0LanguageKit.compile(source: grammar.replacingOccurrences(
            of: #"keyword END = "end";"#, with: #"keyword END = "finish";"#))
        let insensitive = try PL0LanguageKit.compile(source: grammar.replacingOccurrences(
            of: #"keyword END = "end";"#, with: #"keyword END = insensitive("finish");"#))
        let insertions = events([.insert(kind: .end, at: 1)])
        let edits = PL0RecoveryProjection.providerEdits(insertions, source: "x", languageKit: literal)
        #expect(edits.map(\.action) == [.replace(terminal: PL0TokenKind.end.displayName,
            range: .init(location: 1, length: 0), with: " finish")])
        #expect(PL0RecoveryProjection.providerEdits(insertions, source: "x", languageKit: insensitive).isEmpty)
        #expect(PL0Provider.recoveryReplacement(for: .insert(
            terminal: PL0TokenKind.end.displayName, atUTF16Offset: 1)) == " end ")
    }

    private func events(_ actions: [PL0Language.RecoveryAction]) -> [RecoveryEvent] {
        actions.enumerated().map { index, action in
            .init(id: "repair:\(index)", sequence: index, action: action,
                expected: [], diagnosticIDs: [], cost: 1)
        }
    }

    private func apply(_ fixes: [LanguageProviderRecoveryEdit], to source: String) throws -> String {
        // Native order matters for equal-offset insertions. Reverse that order
        // while editing original coordinates so the resulting text preserves it.
        let reversed = fixes.enumerated().sorted {
            $0.element.range.location == $1.element.range.location
                ? $0.offset > $1.offset : $0.element.range.location > $1.element.range.location
        }
        var text = source as NSString
        for (_, fix) in reversed {
            let replacement = try #require(PL0Provider.recoveryReplacement(for: fix.action))
            text = text.replacingCharacters(in: NSRange(location: fix.range.location,
                length: fix.range.length), with: replacement) as NSString
        }
        return text as String
    }
}

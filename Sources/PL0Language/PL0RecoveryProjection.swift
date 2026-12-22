import Foundation
import Grammar
import LL_Parsing
import IncrementalParsing
import Parser

/// Translation only: LL owns the repairs, Parser owns source replay and terminal
/// dispositions. No source scanning, recognition or semantic binding lives here.
enum PL0RecoveryProjection {
    /// Resolve concrete host edits from the active grammar, preserving native
    /// event order, diagnostic links and costs. This does not choose new repairs.
    static func providerEdits(_ events: [RecoveryEvent], source: String,
                              languageKit: PL0LanguageKit) -> [LanguageProviderRecoveryEdit] {
        let spellings = Dictionary(uniqueKeysWithValues:
            languageKit.artifact.lexicalSpecification.significantRules.compactMap { rule -> (String, String)? in
                guard case .literal(let text) = rule.matcher else { return nil }
                return (rule.name, text)
            })
        // Several missing ENDs can share EOF after whitespace. Source neighbors
        // alone cannot separate them. Pad word edges conservatively in that
        // group, so each individual fix and the ordered script are both safe.
        let wordCounts = events.reduce(into: [Int: Int]()) { counts, event in
            guard case .insert(let kind, let offset) = event.action,
                  let text = spellings[kind.grammarName],
                  text.first.map(isWord) == true || text.last.map(isWord) == true else { return }
            counts[offset, default: 0] += 1
        }
        return events.compactMap { event in
            let action: LanguageProviderRecoveryAction
            switch event.action {
            case .insert(let kind, let offset):
                guard let spelling = spellings[kind.grammarName], !spelling.isEmpty,
                      offset >= 0,
                      let bounds = sourceBounds(.init(location: offset, length: 0), in: source) else { return nil }
                let grouped = (wordCounts[offset] ?? 0) > 1
                var text = spelling
                if spelling.first.map(isWord) == true,
                   grouped || source[..<bounds.lowerBound].last.map(isWord) == true { text = " " + text }
                if spelling.last.map(isWord) == true,
                   grouped || source[bounds.upperBound...].first.map(isWord) == true { text += " " }
                action = .replace(terminal: kind.displayName,
                    range: .init(location: offset, length: 0), with: text)
            case .delete(let token):
                guard token.range.length > 0, sourceBounds(token.range, in: source) != nil else { return nil }
                action = .delete(terminal: token.kind.displayName, range: token.range)
            }
            return LanguageProviderRecoveryEdit(action: action,
                expected: event.expected.map(\.displayName), cost: event.cost,
                diagnosticID: event.diagnosticIDs.first)
        }
    }

    private static func sourceBounds(_ range: SourceRange, in source: String) -> Range<String.Index>? {
        let utf16 = source.utf16
        guard range.location >= 0, range.location <= utf16.count,
              range.length >= 0, range.length <= utf16.count - range.location else { return nil }
        // Match SourceChange's strict UTF-16 conversion. Foundation's NSRange
        // bridge alone can admit a position inside a surrogate pair.
        guard let lower = String.Index(utf16.index(utf16.startIndex, offsetBy: range.location), within: source),
              let upper = String.Index(utf16.index(utf16.startIndex, offsetBy: range.end), within: source)
        else { return nil }
        return lower..<upper
    }

    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    static func kind(_ terminal: Terminal) throws -> PL0TokenKind {
        guard case .string(let name) = terminal,
              let kind = PL0TokenKind.allCases.first(where: { $0.grammarName == name }) else {
            throw PL0GrammarParserError.unsupportedTerminal(terminal.description)
        }
        return kind
    }

    static func actions(_ edits: [Parser.RecoveryEdit], tokens: [PL0Token],
                        endOfInput: Int) throws -> [PL0Language.RecoveryAction] {
        // These are the native LL original-cursor coordinates, not the replay's
        // evolving coordinates. LLRecoveryReplay has already validated them.
        try edits.flatMap { edit -> [PL0Language.RecoveryAction] in
            switch edit {
            case .insert(let terminal, let index):
                return [.insert(kind: try kind(terminal), at: index < tokens.count ? tokens[index].range.location : endOfInput)]
            case .delete(_, let index): return [.delete(token: tokens[index])]
            case .skip(let terminals, let index):
                return tokens[index..<(index + terminals.count)].map { .delete(token: $0) }
            }
        }
    }

    /// Native panic context identifies which Statement consumed a skipped
    /// prefix. Associate that site with the next original input boundary; this
    /// preserves source-error roles without recognizing statements from tokens.
    static func statementSites(_ recovery: LLParseResult, tokens: [PL0Token],
                               endOfInput: Int) -> [Int: SourceRange] {
        var boundaries: [Int: Int] = [:]
        for edit in recovery.recoveryEdits {
            guard case .skip(let skipped, let start) = edit, !skipped.isEmpty else { continue }
            let next = start + skipped.count
            boundaries[tokens[start].range.location] = next < tokens.count ? tokens[next].range.location : endOfInput
        }
        var sites: [Int: SourceRange] = [:]
        for diagnostic in recovery.diagnostics where diagnostic.reason == .noViableAlternative
            && diagnostic.context.last?.name == "Statement" {
            guard let range = diagnostic.range else { continue }
            let span = NSRange(range, in: diagnostic.source)
            guard let boundary = boundaries[span.location] else { continue }
            sites[boundary] = SourceRange(location: span.location, length: span.length)
        }
        return sites
    }

    static func diagnostic(_ diagnostic: Parser.ParseDiagnostic, source: String) -> PL0Language.ParseDiagnostic {
        let span = diagnostic.range.map { NSRange($0, in: source) }
        return PL0Language.ParseDiagnostic(severity: diagnostic.severity == .error ? .error : .warning,
            message: diagnostic.message,
            range: SourceRange(location: span?.location ?? source.utf16.count, length: span?.length ?? 0),
            expected: diagnostic.expected.compactMap { try? kind($0) })
    }
}

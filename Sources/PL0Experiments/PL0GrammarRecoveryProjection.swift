import Foundation
import Grammar
import LL_Parsing
import Parser
import PL0Language

/// Translation only: LL owns the repairs, Parser owns source replay and terminal
/// dispositions. No source scanning, recognition or semantic binding lives here.
enum TrialRecoveryProjection {
    static func kind(_ terminal: Terminal) throws -> PL0TokenKind {
        guard case .string(let name) = terminal,
              let kind = PL0TokenKind.allCases.first(where: { $0.grammarName == name }) else {
            throw PL0GrammarCSTTrialError.unsupportedTerminal(terminal.description)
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

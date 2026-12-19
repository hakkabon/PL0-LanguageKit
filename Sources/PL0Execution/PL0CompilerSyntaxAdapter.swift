import IncrementalParsing
import PL0Language
import CompilerBridge
import Foundation

/// Projects PL/0's concrete, recovered CST into Compiler's public parser
/// boundary. PL/0 retains its own semantics because Compiler's demonstration
/// language does not model lexical levels or static links.
public struct PL0CompilerSyntaxAdapter: Sendable {
    public init() {}

    public func adapt(_ analysis: PL0Analysis) -> EcosystemSyntaxNode {
        let rangeMap = CompilerRangeMap(analysis.prepared.sourceSnapshot.text)
        let structure = adapt(analysis.parse.root, rangeMap: rangeMap)
        let terminals = analysis.parse.syntaxTree.terminals.map { terminal in
            let range = rangeMap.range(terminal.range)
            return EcosystemSyntaxNode(
                rule: "terminal.\(terminal.disposition.rawValue)",
                token: EcosystemSyntaxToken(
                    kind: terminal.kind.grammarName,
                    lexeme: terminal.lexeme, range: range),
                range: range)
        }
        return EcosystemSyntaxNode(
            rule: "PL0Document", children: [
                structure,
                EcosystemSyntaxNode(rule: "ConcreteTerminals", children: terminals)
            ], range: rangeMap.range(analysis.parse.root.range))
    }

    private func adapt(_ node: SyntaxNode,
                       rangeMap: CompilerRangeMap) -> EcosystemSyntaxNode {
        EcosystemSyntaxNode(
            rule: node.kind,
            children: node.children.map { adapt($0, rangeMap: rangeMap) },
            range: rangeMap.range(node.range))
    }
}

private struct CompilerRangeMap {
    private let units: [UInt16]
    private let lineStarts: [Int]

    init(_ source: String) {
        units = Array(source.utf16)
        var starts = [0]
        var index = 0
        while index < units.count {
            if units[index] == 13 {
                index += 1
                if index < units.count, units[index] == 10 { index += 1 }
                starts.append(index)
            } else if units[index] == 10 {
                index += 1
                starts.append(index)
            } else {
                index += 1
            }
        }
        lineStarts = starts
    }

    func range(_ sourceRange: SourceRange) -> EcosystemSourceRange {
        EcosystemSourceRange(start: location(sourceRange.location),
                             end: location(sourceRange.end))
    }

    private func location(_ requested: Int) -> EcosystemSourceLocation {
        let offset = min(max(0, requested), units.count)
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        let line = max(0, low - 1)
        return EcosystemSourceLocation(
            offset: offset, line: line + 1,
            column: offset - lineStarts[line] + 1)
    }
}

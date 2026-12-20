import LL_Parsing
import PL0Language

/// Eligibility is based on parser-owned rule slots, not a token recognizer.
/// Only an authored assignment whose entire RHS is absent at ';' or 'end' is
/// supported initially. Genuine epsilon, other holes and independent repairs
/// keep their existing outcomes; this does not guess a value or certify a parse.
enum TrialPartialSyntax {
    static func supports(_ tree: LLRecoverySyntaxTree, tokens: [PL0Token]) -> Bool {
        guard case .node(let root, _) = tree, root.name == "Program" else { return false }
        var holes = 0
        func visit(_ tree: LLRecoverySyntaxTree, assignmentRHS: Bool = false) -> Bool {
            switch tree {
            case .leaf(.source(let index)): return tokens.indices.contains(index)
            case .leaf(.hole(let rule, let index)):
                guard assignmentRHS, rule.name == "Expression", tokens.indices.contains(index),
                      [.semicolon, .end].contains(tokens[index].kind) else { return false }
                holes += 1
                return true
            case .node(let rule, let children):
                let assignment: Bool
                if rule.name == "Statement", children.count == 3,
                   case .leaf(.source(let name)) = children[0],
                   case .leaf(.source(let operation)) = children[1],
                   tokens.indices.contains(name), tokens.indices.contains(operation) {
                    assignment = tokens[name].kind == .identifier && tokens[operation].kind == .assign
                } else { assignment = false }
                return children.enumerated().allSatisfy { index, child in
                    visit(child, assignmentRHS: assignment && index == 2)
                }
            case .leaf(.inserted), .empty: return false
            }
        }
        return visit(tree) && holes > 0
    }
}

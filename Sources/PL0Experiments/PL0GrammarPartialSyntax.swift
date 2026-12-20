import LL_Parsing
import PL0Language

/// Eligibility is based on parser-owned rule slots, not a token recognizer.
/// Holes are supported only inside an authored assignment's arithmetic RHS,
/// before an authored statement/parenthesis boundary. Rule identity comes from
/// LL; no token recognizer guesses which value or operator should fill the hole.
/// Other contexts and independent repairs keep their existing outcomes.
enum TrialPartialSyntax {
    static func supports(_ tree: LLRecoverySyntaxTree, tokens: [PL0Token]) -> Bool {
        guard case .node(let root, _) = tree, root.name == "Program" else { return false }
        var holes = 0
        func visit(_ tree: LLRecoverySyntaxTree, assignmentRHS: Bool = false) -> Bool {
            switch tree {
            case .leaf(.source(let index)): return tokens.indices.contains(index)
            case .leaf(.hole(let rule, let index)):
                guard assignmentRHS, ["Expression", "Term", "Factor"].contains(rule.name),
                      tokens.indices.contains(index),
                      [.semicolon, .end, .rightParen].contains(tokens[index].kind) else { return false }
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
                // Carry the authored-assignment provenance only through the
                // known arithmetic grammar roles, including parentheses and
                // operator tails. It must not leak into conditions/declarations.
                let arithmetic = assignmentRHS &&
                    ["Expression", "Sign", "Term", "MoreTerms", "Factor", "MoreFactors"].contains(rule.name)
                return children.enumerated().allSatisfy { index, child in
                    visit(child, assignmentRHS: arithmetic || (assignment && index == 2))
                }
            case .leaf(.inserted), .empty: return false
            }
        }
        return visit(tree) && holes > 0
    }
}

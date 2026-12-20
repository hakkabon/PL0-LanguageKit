import LL_Parsing
import PL0Language

/// Eligibility follows parser-owned rule slots. Arithmetic holes require an
/// authored assignment, or a condition with an authored predicate/operator and
/// clause delimiter. No source recognizer guesses a missing value or operator.
enum TrialPartialSyntax {
    private enum Context {
        case arithmetic(followers: [PL0TokenKind])
        case condition(follower: PL0TokenKind)
    }

    static func supports(_ tree: LLRecoverySyntaxTree, tokens: [PL0Token]) -> Bool {
        guard case .node(let root, _) = tree, root.name == "Program" else { return false }
        var holes = 0
        func authoredKind(_ tree: LLRecoverySyntaxTree) -> PL0TokenKind? {
            guard case .leaf(.source(let index)) = tree, tokens.indices.contains(index) else { return nil }
            return tokens[index].kind
        }
        func visit(_ tree: LLRecoverySyntaxTree, context: Context? = nil) -> Bool {
            switch tree {
            case .leaf(.source(let index)): return tokens.indices.contains(index)
            case .leaf(.hole(let rule, let index)):
                guard case .arithmetic(let followers) = context,
                      ["Expression", "Term", "Factor"].contains(rule.name),
                      tokens.indices.contains(index), followers.contains(tokens[index].kind) else { return false }
                holes += 1
                return true
            case .node(let rule, let children):
                // These are semantic entry slots in an already recognized rule,
                // not another grammar or token scanner. Body statements receive
                // no inherited value context; they establish their own frame.
                var entries: [Int: Context] = [:]
                if rule.name == "Statement", children.count == 3,
                   authoredKind(children[0]) == .identifier, authoredKind(children[1]) == .assign {
                    entries[2] = .arithmetic(followers: [.semicolon, .end, .rightParen])
                } else if rule.name == "Statement", children.count == 4,
                          let opening = authoredKind(children[0]), let closing = authoredKind(children[2]),
                          (opening == .ifKeyword && closing == .then) || (opening == .whileKeyword && closing == .doKeyword) {
                    entries[1] = .condition(follower: closing)
                } else if rule.name == "Condition", case .condition(let closing) = context {
                    if children.count == 2, authoredKind(children[0]) == .odd {
                        entries[1] = .arithmetic(followers: [closing, .rightParen])
                    } else if children.count == 3,
                              case .node(let relation, let fields) = children[1], relation.name == "Relation",
                              fields.count == 1, let operation = authoredKind(fields[0]), operation.isRelationalOperator {
                        // The left expression ends at this exact authored
                        // operator; the right ends at the authored then/do.
                        entries[0] = .arithmetic(followers: [operation, .rightParen])
                        entries[2] = .arithmetic(followers: [closing, .rightParen])
                    }
                }
                let arithmetic = ["Expression", "Sign", "Term", "MoreTerms", "Factor", "MoreFactors"].contains(rule.name)
                return children.enumerated().allSatisfy { index, child in
                    let inherited: Context?
                    if arithmetic, case .arithmetic = context { inherited = context }
                    else { inherited = nil }
                    return visit(child, context: entries[index] ?? inherited)
                }
            case .leaf(.inserted), .empty: return false
            }
        }
        return visit(tree) && holes > 0
    }
}

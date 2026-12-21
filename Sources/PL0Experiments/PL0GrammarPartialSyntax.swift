import LL_Parsing
import PL0Language

/// Eligibility follows parser-owned rule slots. Arithmetic holes require an
/// authored assignment, or a condition with an authored predicate/operator and
/// clause delimiter. Declaration-name holes require an authored equality and
/// numeric value. No source recognizer guesses a missing name, value or operator.
enum TrialPartialSyntax {
    private enum Context {
        case assignmentTarget
        case constantName
        case relation
        case conditionTail(follower: PL0TokenKind)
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
                guard tokens.indices.contains(index) else { return false }
                switch context {
                case .conditionTail(let follower):
                    guard ["Relation", "Expression"].contains(rule.name), tokens[index].kind == follower else { return false }
                case .relation:
                    guard rule.name == "Relation" else { return false }
                case .constantName:
                    guard rule.name == "ConstantName", tokens[index].kind == .equal else { return false }
                case .assignmentTarget:
                    guard rule.name == "AssignmentTarget", tokens[index].kind == .assign else { return false }
                case .arithmetic(let followers):
                    guard ["Expression", "Term", "Factor"].contains(rule.name),
                          followers.contains(tokens[index].kind) else { return false }
                default: return false
                }
                holes += 1
                return true
            case .node(let rule, let children):
                // These are semantic entry slots in an already recognized rule,
                // not another grammar or token scanner. Body statements receive
                // no inherited value context; they establish their own frame.
                var entries: [Int: Context] = [:]
                // Require both authored punctuation and value. A missing name
                // never authorizes recovering a missing value or declaration keyword.
                if rule.name == "ConstDefinition", children.count == 3,
                   authoredKind(children[1]) == .equal, authoredKind(children[2]) == .number {
                    entries[0] = .constantName
                } else if rule.name == "Statement", children.count == 3,
                   authoredKind(children[1]) == .assign {
                    // The named grammar role, including a typed hole, is the
                    // target. Its absence never changes the RHS into an lvalue.
                    let target = children[0]
                    let recognized: Bool
                    switch target {
                    case .node(let name, let fields):
                        recognized = name.name == "AssignmentTarget" && fields.count == 1
                            && authoredKind(fields[0]) == .identifier
                    case .leaf(.hole(let name, _)): recognized = name.name == "AssignmentTarget"
                    default: recognized = false
                    }
                    guard recognized else { return false }
                    entries[0] = .assignmentTarget
                    entries[2] = .arithmetic(followers: [.semicolon, .end, .rightParen])
                } else if rule.name == "Statement", children.count == 4,
                          let opening = authoredKind(children[0]), let closing = authoredKind(children[2]),
                          (opening == .ifKeyword && closing == .then) || (opening == .whileKeyword && closing == .doKeyword) {
                    entries[1] = .condition(follower: closing)
                } else if rule.name == "Condition", case .condition(let closing) = context {
                    if children.count == 2, authoredKind(children[0]) == .odd {
                        entries[1] = .arithmetic(followers: [closing, .rightParen])
                    } else if children.count == 3,
                              case .leaf(.hole(let relation, _)) = children[1], relation.name == "Relation" {
                        // An authored left operand is mandatory. Either retain
                        // a fully authored right operand, or mark the whole tail
                        // incomplete at its clause boundary. Never infer odd,
                        // an operator spelling, or another value.
                        func sourceOnly(_ tree: LLRecoverySyntaxTree) -> Bool {
                            switch tree {
                            case .leaf(.source): return true
                            case .node(_, let children): return children.allSatisfy(sourceOnly)
                            default: return false
                            }
                        }
                        guard case .node(let left, _) = children[0], left.name == "Expression",
                              sourceOnly(children[0]) else { return false }
                        if case .leaf(.hole(let right, _)) = children[2], right.name == "Expression" {
                            // A clause delimiter proves where the unfinished
                            // condition ends; it does not prove the intended form.
                            entries[1] = .conditionTail(follower: closing)
                            entries[2] = .conditionTail(follower: closing)
                        } else {
                            guard case .node(let right, _) = children[2], right.name == "Expression",
                                  sourceOnly(children[2]) else { return false }
                            entries[1] = .relation
                        }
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

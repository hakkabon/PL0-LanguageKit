import PL0Language

/// Lowers the canonical parser CST. Token lookups supply literal/operator
/// spelling only; nesting, precedence and statement ownership come from syntax.
final class PL0BytecodeLowerer {
    private let syntax: ConcreteSyntaxTree
    private let semantics: PL0SemanticModel
    private let terminals: [SourceRange: CSTTerminal]
    private let declarations: [SourceRange: PL0Symbol]
    private let bindings: [SourceRange: String]
    private let symbols: [String: PL0Symbol]
    private var instructions: [PL0Instruction] = []
    private var procedureAddresses: [String: Int] = [:]
    private var level = 0

    init(syntax: ConcreteSyntaxTree, semantics: PL0SemanticModel) {
        self.syntax = syntax
        self.semantics = semantics
        terminals = Dictionary(uniqueKeysWithValues: syntax.terminals.filter { $0.disposition == .source }.map { ($0.range, $0) })
        declarations = Dictionary(uniqueKeysWithValues: semantics.symbols.map { ($0.declarationRange, $0) })
        bindings = Dictionary(uniqueKeysWithValues: semantics.references.map { ($0.range, $0.symbolID) })
        symbols = Dictionary(uniqueKeysWithValues: semantics.symbols.map { ($0.id, $0) })
    }

    func compileProgram() throws -> PL0Program {
        guard syntax.root.kind == "Program", syntax.root.children.count == 1, let block = syntax.root.children.first,
              block.kind == "Block" else { throw malformed(syntax.root) }
        try compileBlock(block, isMain: true)
        let globals = semantics.symbols.filter { $0.kind == .variable && $0.lexicalLevel == 0 }
            .compactMap { symbol in symbol.slot.map { PL0Global(name: symbol.name, slot: $0) } }
            .sorted { $0.slot < $1.slot }
        return .init(instructions: instructions, globals: globals)
    }

    private func compileBlock(_ node: SyntaxNode, isMain: Bool) throws {
        let jump = emit(.jump, at: node.range)
        var variableCount = 0
        for child in node.children {
            switch child.kind {
            case "ConstDeclaration": break // Values already belong to semantic facts.
            case "VarDeclaration":
                for name in child.children {
                    guard name.kind == "DeclarationName", let symbol = declarations[name.range],
                          symbol.kind == .variable, symbol.lexicalLevel == level,
                          symbol.slot == variableCount else { throw malformed(name) }
                    variableCount += 1
                }
            case "ProcedureDeclaration":
                guard let name = child.children.first(where: { $0.kind == "DeclarationName" }),
                      let symbol = declarations[name.range], symbol.kind == .procedure, symbol.lexicalLevel == level,
                      let body = child.children.first(where: { $0.kind == "Block" }) else { throw malformed(child) }
                // Register before the body so recursive calls see this entry.
                // Semantic binding controls visibility; no second name lookup.
                procedureAddresses[symbol.id] = instructions.count
                level += 1
                try compileBlock(body, isMain: false)
                level -= 1
            default: break
            }
        }
        patch(jump, operand: instructions.count)
        emit(.allocate, operand: variableCount, at: node.range)
        let statements = node.children.filter { !["ConstDeclaration", "VarDeclaration", "ProcedureDeclaration"].contains($0.kind) }
        guard statements.count == 1 else { throw malformed(node) }
        try compileStatement(statements[0])
        emit(isMain ? .halt : .return, at: .init(location: node.range.end, length: 0))
    }

    private func bound(_ node: SyntaxNode) throws -> PL0Symbol {
        guard let id = bindings[node.range], let symbol = symbols[id], symbol.lexicalLevel <= level else { throw malformed(node) }
        return symbol
    }

    private func compileStatement(_ node: SyntaxNode) throws {
        switch node.kind {
        case "EmptyStatement": break
        case "BeginStatement":
            for child in node.children { try compileStatement(child) }
        case "Assignment":
            guard node.children.count == 2, node.children[0].kind == "AssignmentTarget" else { throw malformed(node) }
            let target = node.children[0]
            let symbol = try bound(target)
            guard symbol.kind == .variable, let slot = symbol.slot else { throw malformed(target) }
            try compileValue(node.children[1])
            emit(.store, operand: level - symbol.lexicalLevel, secondary: slot, at: target.range)
        case "Call":
            guard let target = node.children.first, target.kind == "ProcedureReference" else { throw malformed(node) }
            let symbol = try bound(target)
            guard symbol.kind == .procedure, let address = procedureAddresses[symbol.id] else { throw malformed(target) }
            emit(.call, operand: level - symbol.lexicalLevel, secondary: address, at: target.range)
        case "IfStatement", "WhileStatement":
            guard node.children.count == 2 else { throw malformed(node) }
            let loop = instructions.count
            try compileCondition(node.children[0])
            let exit = emit(.jumpIfFalse, at: node.range)
            try compileStatement(node.children[1])
            if node.kind == "WhileStatement" { emit(.jump, operand: loop, at: node.range) }
            patch(exit, operand: instructions.count)
        default: throw malformed(node)
        }
    }

    private func compileCondition(_ node: SyntaxNode) throws {
        if node.kind == "OddCondition", node.children.count == 1 {
            try compileValue(node.children[0]); emit(.odd, at: node.range)
        } else if node.kind == "Comparison", node.children.count == 3,
                  node.children[1].kind == "RelationOperator" {
            try compileValue(node.children[0])
            try compileValue(node.children[2])
            try emitOperator(node.children[1])
        } else { throw malformed(node) }
    }

    private func compileValue(_ node: SyntaxNode) throws {
        switch node.kind {
        case "Identifier":
            let symbol = try bound(node)
            switch symbol.kind {
            case .constant:
                guard let value = symbol.constantValue else { throw malformed(node) }
                emit(.push, operand: value, at: node.range)
            case .variable:
                guard let slot = symbol.slot else { throw malformed(node) }
                emit(.load, operand: level - symbol.lexicalLevel, secondary: slot, at: node.range)
            case .procedure: throw malformed(node)
            }
        case "Number":
            guard let token = terminals[node.range], token.kind == .number,
                  let value = Int(token.lexeme) else { throw malformed(node) }
            emit(.push, operand: value, at: node.range)
        case "ParenthesizedExpression":
            guard node.children.count == 1 else { throw malformed(node) }
            try compileValue(node.children[0])
        case "Expression", "Term":
            var children = node.children[...]
            let unary = children.first?.kind == "UnaryOperator" ? children.removeFirst() : nil
            guard let first = children.popFirst() else { throw malformed(node) }
            try compileValue(first)
            if let unary {
                guard let token = terminals[unary.range], token.kind == .plus || token.kind == .minus else { throw malformed(unary) }
                if token.kind == .minus { emit(.negate, at: unary.range) }
            }
            // Parser nesting fixes precedence; sibling order fixes left
            // associativity. There is no token cursor or expression recognizer.
            while let operation = children.popFirst() {
                guard operation.kind == "BinaryOperator", let right = children.popFirst() else { throw malformed(node) }
                try compileValue(right)
                try emitOperator(operation)
            }
        default: throw malformed(node)
        }
    }

    private func emitOperator(_ node: SyntaxNode) throws {
        guard let token = terminals[node.range] else { throw malformed(node) }
        let opcode: PL0Opcode
        switch (node.kind, token.kind) {
        case ("BinaryOperator", .plus): opcode = .add
        case ("BinaryOperator", .minus): opcode = .subtract
        case ("BinaryOperator", .star): opcode = .multiply
        case ("BinaryOperator", .slash): opcode = .divide
        case ("RelationOperator", .equal): opcode = .equal
        case ("RelationOperator", .notEqual): opcode = .notEqual
        case ("RelationOperator", .less): opcode = .less
        case ("RelationOperator", .lessEqual): opcode = .lessEqual
        case ("RelationOperator", .greater): opcode = .greater
        case ("RelationOperator", .greaterEqual): opcode = .greaterEqual
        default: throw malformed(node)
        }
        emit(opcode, at: node.range)
    }

    private func malformed(_ node: SyntaxNode) -> PL0CompilationError {
        semantic("Unsupported or inconsistent compiler syntax: \(node.kind)", at: node.range)
    }

    @discardableResult
    private func emit(_ opcode: PL0Opcode, operand: Int = 0,
                      secondary: Int = 0, at range: SourceRange) -> Int {
        let address = instructions.count
        instructions.append(PL0Instruction(id: address, opcode: opcode,
                                           operand: operand,
                                           secondaryOperand: secondary,
                                           range: range))
        return address
    }

    private func patch(_ address: Int, operand: Int) {
        let old = instructions[address]
        instructions[address] = PL0Instruction(
            id: old.id, opcode: old.opcode, operand: operand,
            secondaryOperand: old.secondaryOperand, range: old.range)
    }

    private func semantic(_ message: String, at range: SourceRange) -> PL0CompilationError {
        .semantic(message: message, range: range)
    }
}

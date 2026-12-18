import IncrementalParsing
import PL0Language
import Foundation

public enum PL0Opcode: String, Sendable {
    case push, load, store, call, allocate, jump, jumpIfFalse
    case negate, add, subtract, multiply, divide, odd
    case equal, notEqual, less, lessEqual, greater, greaterEqual
    case `return`, halt
}

public struct PL0Instruction: Sendable, Equatable, Identifiable {
    public let id: Int
    public let opcode: PL0Opcode
    public let operand: Int
    public let secondaryOperand: Int
    public let range: SourceRange

    public init(id: Int, opcode: PL0Opcode, operand: Int = 0,
                secondaryOperand: Int = 0, range: SourceRange = .zero) {
        self.id = id
        self.opcode = opcode
        self.operand = operand
        self.secondaryOperand = secondaryOperand
        self.range = range
    }

    public var listing: String {
        let arguments = switch opcode {
        case .push, .allocate, .jump, .jumpIfFalse: " \(operand)"
        case .load, .store, .call: " \(operand), \(secondaryOperand)"
        default: ""
        }
        return String(format: "%04d  %@%@", id, opcode.rawValue, arguments)
    }
}

public struct PL0Global: Sendable, Equatable {
    public let name: String
    public let slot: Int

    public init(name: String, slot: Int) {
        self.name = name
        self.slot = slot
    }
}

public struct PL0Program: Sendable, Equatable {
    public let instructions: [PL0Instruction]
    public let globals: [PL0Global]

    public init(instructions: [PL0Instruction], globals: [PL0Global]) {
        self.instructions = instructions
        self.globals = globals
    }
}

public struct PL0RuntimeValue: Sendable, Equatable, Identifiable {
    public let name: String
    public let value: Int
    public var id: String { name }
}

public struct PL0ExecutionResult: Sendable, Equatable {
    public let globals: [PL0RuntimeValue]
    public let executedInstructionCount: Int
    public let maximumStackDepth: Int
}

public enum PL0RuntimeError: Error, Sendable, Equatable, CustomStringConvertible {
    case instructionLimitExceeded(Int)
    case divisionByZero(Int)
    case arithmeticOverflow(Int)
    case stackUnderflow(Int)
    case invalidInstructionPointer(Int)
    case invalidLexicalAddress(Int)

    public var description: String {
        switch self {
        case let .instructionLimitExceeded(limit):
            "Execution stopped after the \(limit)-instruction safety limit"
        case let .divisionByZero(pc): "Division by zero at instruction \(pc)"
        case let .arithmeticOverflow(pc): "Integer overflow at instruction \(pc)"
        case let .stackUnderflow(pc): "Stack underflow at instruction \(pc)"
        case let .invalidInstructionPointer(pc): "Invalid instruction address \(pc)"
        case let .invalidLexicalAddress(pc): "Invalid lexical address at instruction \(pc)"
        }
    }
}

/// Bounded integer VM. The explicit instruction limit makes accidental or
/// deliberate infinite loops safe to run from the editor.
public struct PL0VirtualMachine: Sendable {
    public let instructionLimit: Int

    public init(instructionLimit: Int = 100_000) {
        self.instructionLimit = max(1, instructionLimit)
    }

    public func run(_ program: PL0Program) throws -> PL0ExecutionResult {
        struct Frame {
            var variables: [Int] = []
            let staticParent: Int?
            let returnPC: Int?
        }

        var frames = [Frame(staticParent: nil, returnPC: nil)]
        var values: [Int] = []
        var pc = 0
        var steps = 0
        var maximumStackDepth = 0

        func lexicalFrame(from start: Int, depth: Int) -> Int? {
            var frame = start
            for _ in 0..<depth {
                guard let parent = frames[frame].staticParent else { return nil }
                frame = parent
            }
            return frame
        }
        func pop(_ instructionPC: Int) throws -> Int {
            guard let value = values.popLast() else {
                throw PL0RuntimeError.stackUnderflow(instructionPC)
            }
            return value
        }

        execution: while true {
            guard steps < instructionLimit else {
                throw PL0RuntimeError.instructionLimitExceeded(instructionLimit)
            }
            guard program.instructions.indices.contains(pc) else {
                throw PL0RuntimeError.invalidInstructionPointer(pc)
            }
            let instruction = program.instructions[pc]
            let instructionPC = pc
            pc += 1
            steps += 1

            switch instruction.opcode {
            case .push:
                values.append(instruction.operand)
            case .allocate:
                frames[frames.count - 1].variables = Array(
                    repeating: 0, count: instruction.operand)
            case .load, .store:
                guard let frame = lexicalFrame(from: frames.count - 1,
                                               depth: instruction.operand),
                      frames[frame].variables.indices.contains(instruction.secondaryOperand)
                else { throw PL0RuntimeError.invalidLexicalAddress(instructionPC) }
                if instruction.opcode == .load {
                    values.append(frames[frame].variables[instruction.secondaryOperand])
                } else {
                    frames[frame].variables[instruction.secondaryOperand] = try pop(instructionPC)
                }
            case .call:
                guard let parent = lexicalFrame(from: frames.count - 1,
                                                depth: instruction.operand)
                else { throw PL0RuntimeError.invalidLexicalAddress(instructionPC) }
                frames.append(Frame(staticParent: parent, returnPC: pc))
                pc = instruction.secondaryOperand
            case .return:
                guard frames.count > 1, let returnPC = frames.last?.returnPC else {
                    throw PL0RuntimeError.invalidLexicalAddress(instructionPC)
                }
                frames.removeLast()
                pc = returnPC
            case .jump:
                pc = instruction.operand
            case .jumpIfFalse:
                if try pop(instructionPC) == 0 { pc = instruction.operand }
            case .negate:
                let result = 0.subtractingReportingOverflow(try pop(instructionPC))
                guard !result.overflow else {
                    throw PL0RuntimeError.arithmeticOverflow(instructionPC)
                }
                values.append(result.partialValue)
            case .add, .subtract, .multiply, .divide,
                 .equal, .notEqual, .less, .lessEqual, .greater, .greaterEqual:
                let rhs = try pop(instructionPC)
                let lhs = try pop(instructionPC)
                let value: Int
                switch instruction.opcode {
                case .add:
                    let result = lhs.addingReportingOverflow(rhs)
                    guard !result.overflow else {
                        throw PL0RuntimeError.arithmeticOverflow(instructionPC)
                    }
                    value = result.partialValue
                case .subtract:
                    let result = lhs.subtractingReportingOverflow(rhs)
                    guard !result.overflow else {
                        throw PL0RuntimeError.arithmeticOverflow(instructionPC)
                    }
                    value = result.partialValue
                case .multiply:
                    let result = lhs.multipliedReportingOverflow(by: rhs)
                    guard !result.overflow else {
                        throw PL0RuntimeError.arithmeticOverflow(instructionPC)
                    }
                    value = result.partialValue
                case .divide:
                    guard rhs != 0 else { throw PL0RuntimeError.divisionByZero(instructionPC) }
                    guard !(lhs == Int.min && rhs == -1) else {
                        throw PL0RuntimeError.arithmeticOverflow(instructionPC)
                    }
                    value = lhs / rhs
                case .equal: value = lhs == rhs ? 1 : 0
                case .notEqual: value = lhs != rhs ? 1 : 0
                case .less: value = lhs < rhs ? 1 : 0
                case .lessEqual: value = lhs <= rhs ? 1 : 0
                case .greater: value = lhs > rhs ? 1 : 0
                case .greaterEqual: value = lhs >= rhs ? 1 : 0
                default: fatalError("unreachable opcode")
                }
                values.append(value)
            case .odd:
                values.append((try pop(instructionPC)) % 2 == 0 ? 0 : 1)
            case .halt:
                break execution
            }
            maximumStackDepth = max(maximumStackDepth, values.count)
        }

        let globals = program.globals.map { global in
            PL0RuntimeValue(name: global.name,
                            value: frames[0].variables[global.slot])
        }
        return PL0ExecutionResult(globals: globals,
                                  executedInstructionCount: steps,
                                  maximumStackDepth: maximumStackDepth)
    }
}

import PL0Language
import Foundation
import LanguageExperimentProtocol
import IncrementalParsing

/// PL/0 projection into the shared, language-neutral experiment schema.
/// Keeping this adapter outside the schema target prevents PL/0 token and tree
/// types from leaking into Grammar-REPL, Grammar-Workbench, or other clients.
public enum PL0ExperimentContract {
    public static func grammarArtifact(
        source: String,
        revision: UInt64 = 1,
        artifactID: String = "org.hakkabon.modedit.pl0",
        notation: String = "Workbench",
        normalForm: String? = "BNF"
    ) throws -> GrammarArtifactIdentity {
        try .sourceArtifact(id: artifactID, languageID: "pl0",
                            revision: revision, notation: notation,
                            source: source, normalForm: normalForm)
    }

    public static func bundle(
        id: String,
        title: String,
        runs: [ParseExperimentRun],
        metadata: [String: String] = [:]
    ) throws -> LanguageExperimentBundle {
        try LanguageExperimentBundle(id: id, title: title,
                                     runs: runs, metadata: metadata)
    }
}

public extension ParseResult {
    /// Creates a complete, reproducible record for one parse. The full source
    /// is deliberately retained so a saved bundle does not depend on an editor
    /// buffer or a grammar service still being available.
    func experimentRun(
        snapshot: PL0Language.SourceSnapshot,
        documentURI: String,
        grammar: GrammarArtifactIdentity? = nil,
        runID: String? = nil,
        semanticReuse: PL0SemanticReuseMetrics? = nil
    ) throws -> ParseExperimentRun {
        guard version == snapshot.version else {
            throw ExperimentContractError.inconsistentRevision
        }

        let grammar = grammar ?? grammarArtifact
        guard grammar.artifactID == grammarArtifact.artifactID,
              grammar.revision == grammarArtifact.revision,
              grammar.fingerprint == grammarArtifact.fingerprint else {
            throw PL0LanguageKitError.artifactMismatch(
                expected: grammarArtifact.fingerprint, actual: grammar.fingerprint)
        }
        let document = try DocumentRevision(
            uri: documentURI, languageID: "pl0", revision: snapshot.version,
            coordinateSpace: .utf16, sourceLength: snapshot.text.utf16.count,
            sourceFingerprint: StableFingerprint.fnv1a64(snapshot.text))
        let source = try SourceArtifact(document: document, text: snapshot.text)
        var experimentTokens = try losslessTokens.map { token in
            let kind: String
            let channel: ExperimentTokenChannel
            switch token.kind {
            case .token(let tokenKind):
                kind = tokenKind.rawValue
                channel = tokenKind == .invalid ? .invalid : .source
            case .trivia(let triviaKind):
                kind = "trivia.\(triviaKind.rawValue)"
                channel = .trivia
            }
            return try ExperimentToken(
                id: token.id, kind: kind, lexeme: token.lexeme,
                range: ExperimentRange(location: token.range.location,
                                       length: token.range.length),
                channel: channel)
        }
        if let eof = tokens.last(where: { $0.kind == .endOfFile }) {
            experimentTokens.append(try ExperimentToken(
                id: eof.id, kind: eof.kind.rawValue, lexeme: eof.lexeme,
                range: ExperimentRange(location: eof.range.location,
                                       length: eof.range.length),
                channel: .endOfFile))
        }
        let tokenSnapshot = try TokenSnapshot(document: document, grammar: grammar,
                                              tokens: experimentTokens)
        let execution = try executionPath()
        let diagnosticEvidence = try diagnostics.map { diagnostic in
            let severity: ExperimentDiagnosticSeverity = switch diagnostic.severity {
            case .error: .error
            case .warning: .warning
            case .information: .information
            }
            return try ExperimentDiagnostic(
                id: diagnostic.id,
                severity: severity,
                message: diagnostic.message,
                range: ExperimentRange(location: diagnostic.range.location,
                                       length: diagnostic.range.length),
                expected: diagnostic.expected.map(\.rawValue))
        }
        let recoveryEdits = try recovery.events.map { event in
            switch event.action {
            case let .insert(kind, offset):
                try ExperimentRecoveryEdit(
                    sequence: event.sequence, kind: .insert,
                    tokenKind: kind.rawValue,
                    range: ExperimentRange(location: offset, length: 0),
                    cost: event.cost, diagnosticIDs: event.diagnosticIDs)
            case let .delete(token):
                try ExperimentRecoveryEdit(
                    sequence: event.sequence, kind: .delete,
                    tokenKind: token.kind.rawValue, tokenID: token.id,
                    range: ExperimentRange(location: token.range.location,
                                           length: token.range.length),
                    cost: event.cost, diagnosticIDs: event.diagnosticIDs)
            }
        }

        let reuse = try reuseEvidence(snapshot: snapshot,
                                      semanticReuse: semanticReuse)
        let operationMeasurements = try measurementsForExperiment()
        let status: ExperimentParseStatus = syntaxAvailability == .diagnosticsOnly
            ? .rejected : (recovery.isClean && diagnostics.isEmpty ? .accepted : .recovered)

        return try ParseExperimentRun(
            id: runID ?? "\(snapshot.version):\(parser.id)",
            source: source, grammar: grammar, tokenSnapshot: tokenSnapshot,
            execution: execution, disposition: .completed, status: status,
            diagnostics: diagnosticEvidence,
            recovery: RecoveryEvidence(edits: recoveryEdits), reuse: reuse,
            measurements: operationMeasurements,
            syntaxFingerprint: syntaxAvailability == .diagnosticsOnly ? nil : StableFingerprint.fnv1a64(root.outline()))
    }

    private func executionPath() throws -> EngineExecutionPath {
        let requested = try experimentEngine(parser)
        let fallbackReason: String?
        switch algorithmArtifact {
        case .lr(let artifact) where !artifact.recognition.accepted:
            fallbackReason = "SLR recognizer rejected the input; canonical grammar-driven LL analysis produced the editor result."
        case .earley(let artifact) where !artifact.recognition.accepted:
            fallbackReason = "Earley recognizer rejected the input; canonical grammar-driven LL analysis produced the editor result."
        case .lr where tokens.contains(where: { $0.kind == .invalid }),
             .earley where tokens.contains(where: { $0.kind == .invalid }):
            fallbackReason = "Lexical diagnostics prevented canonical syntax analysis."
        default:
            fallbackReason = nil
        }
        if let fallbackReason {
            let fallback = try ExperimentEngineIdentity(
                id: "grammar-ll", displayName: "Grammar LL",
                algorithm: "LL(1) grammar CST projection", implementation: "LL-Parsing.LLParser + PL0-LanguageKit.PL0Language")
            return try EngineExecutionPath(requested: requested, effective: fallback,
                                           fallbackReason: fallbackReason)
        }
        return try EngineExecutionPath(requested: requested, effective: requested)
    }

    private func experimentEngine(_ descriptor: ParserDescriptor) throws -> ExperimentEngineIdentity {
        let algorithm = switch descriptor.id {
        case "reference-ll": "LL recursive descent"
        case "grammar-ll", "grammar-ll-cst-trial": "LL(1) grammar CST projection"
        case "slr-1": "SLR(1)"
        case "earley": "Earley"
        default: descriptor.displayName
        }
        let implementation: String
        switch descriptor.id {
        case "grammar-ll": implementation = "LL-Parsing.LLParser + PL0-LanguageKit.PL0Language"
        case "reference-ll": implementation = "PL0-LanguageKit.PL0Experiments.ReferencePL0Parser"
        case "grammar-ll-cst-trial": implementation = "LL-Parsing.LLParser + PL0-LanguageKit.PL0Experiments"
        default: implementation = "PL0-LanguageKit.PL0Language"
        }
        return try ExperimentEngineIdentity(
            id: descriptor.id, displayName: descriptor.displayName,
            algorithm: algorithm, implementation: implementation)
    }

    private func reuseEvidence(
        snapshot: PL0Language.SourceSnapshot,
        semanticReuse: PL0SemanticReuseMetrics?
    ) throws -> ReuseEvidence {
        let lex = metrics.incrementalLexing
        let parsing = metrics.incrementalParsing
        var values = [IncrementalParsing.ReuseMeasurement(
            dimension: .tokens,
            reused: lex.reusedPrefixTokenCount + lex.reusedSuffixTokenCount,
            rebuilt: lex.generatedTokenCount,
            strategy: lex.incremental ? "restart-and-converge" : "full-tokenization")]
        values.append(IncrementalParsing.ReuseMeasurement(
            dimension: .syntaxNodes, reused: parsing.reusedNodeCount,
            rebuilt: parsing.parsedNodeCount,
            strategy: parsing.incremental ? "stable-token-region-cache" : "full-parse"))
        if let semanticReuse {
            values.append(IncrementalParsing.ReuseMeasurement(
                dimension: .semanticNodes,
                reused: semanticReuse.reusedSymbolCount
                    + semanticReuse.reusedReferenceCount,
                rebuilt: semanticReuse.rebuiltSymbolCount
                    + semanticReuse.rebuiltReferenceCount,
                removed: semanticReuse.dependencyInvalidationCount,
                strategy: semanticReuse.incremental
                    ? "stable-binding-dependency-cache" : "full-semantic-analysis"))
        }
        if let artifactEvidence = algorithmArtifact.map({ artifact in
            switch artifact {
            case .lr(let value): value.incrementalEvidence
            case .earley(let value): value.incrementalEvidence
            }
        }) {
            let existing = Set(values.map(\.dimension))
            // The core execution contract deliberately permits engine-specific
            // dimensions, while the portable experiment schema is closed. Keep
            // native detail on the parser artifact and project only dimensions
            // that can be replayed by every experiment consumer.
            let portableDimensions = Set([
                "tokens", "parserStates", "syntaxNodes", "chartColumns",
                "chartFacts", "forestNodes", "semanticNodes", "irNodes",
            ])
            values.append(contentsOf: artifactEvidence.measurements.filter {
                !existing.contains($0.dimension)
                    && portableDimensions.contains($0.dimension.rawValue)
            })
        }
        let incremental = lex.incremental || parsing.incremental
            || semanticReuse?.incremental == true || {
            switch algorithmArtifact {
            case .lr(let artifact): artifact.incrementalEvidence.strategy == .incremental
            case .earley(let artifact): artifact.incrementalEvidence.strategy == .incremental
            case nil: false
            }
        }()
        let inferredBase = incremental ? (semanticReuse?.baseVersion
            ?? snapshot.edit?.baseVersion
            ?? (snapshot.version > 0 ? snapshot.version - 1 : 0)) : nil
        return try IncrementalExecutionEvidence(
            strategy: incremental ? .incremental : .full,
            measurements: values
        ).experimentReuseEvidence(baseRevision: inferredBase)
    }

    private func measurementsForExperiment() throws -> [ExperimentMeasurement] {
        var values = [
            try ExperimentMeasurement(name: "sourceLength", value: UInt64(metrics.sourceLength), unit: "utf16CodeUnits"),
            try ExperimentMeasurement(name: "tokenCount", value: UInt64(metrics.tokenCount), unit: "tokens"),
            try ExperimentMeasurement(name: "lexingDuration", value: metrics.lexingNanoseconds, unit: "nanoseconds"),
            try ExperimentMeasurement(name: "parsingDuration", value: metrics.parsingNanoseconds, unit: "nanoseconds"),
            try ExperimentMeasurement(name: "recoveryCount", value: UInt64(metrics.recoveryCount), unit: "edits"),
        ]
        switch algorithmArtifact {
        case .lr(let artifact):
            values += [
                try ExperimentMeasurement(name: "configurations", value: UInt64(artifact.recognition.configurationCount), unit: "configurations"),
                try ExperimentMeasurement(name: "peakFrontier", value: UInt64(artifact.recognition.maximumFrontierSize), unit: "stackEntries"),
                try ExperimentMeasurement(name: "parserResumePrefix", value: UInt64(artifact.reusedTokenCount), unit: "tokens"),
            ]
        case .earley(let artifact):
            values += [
                try ExperimentMeasurement(name: "configurations", value: UInt64(artifact.recognition.configurationCount), unit: "chartItems"),
                try ExperimentMeasurement(name: "peakFrontier", value: UInt64(artifact.recognition.maximumFrontierSize), unit: "chartItems"),
            ]
            if let forest = artifact.forest {
                values += [
                    try ExperimentMeasurement(name: "forestNodes", value: UInt64(forest.nodes.count), unit: "nodes"),
                    try ExperimentMeasurement(name: "packedAlternatives", value: UInt64(forest.nodes.filter { $0.kind == .packed }.count), unit: "alternatives"),
                ]
            }
        case nil:
            break
        }
        return values
    }
}

public extension PL0Analysis {
    /// Exports syntax and semantic evidence from the same prepared revision.
    /// Calling the parse-only overload remains useful for parser experiments;
    /// this overload additionally publishes dependency-aware semantic reuse.
    func experimentRun(
        documentURI: String,
        grammar: GrammarArtifactIdentity? = nil,
        runID: String? = nil
    ) throws -> ParseExperimentRun {
        try parse.experimentRun(
            snapshot: prepared.snapshot, documentURI: documentURI,
            grammar: grammar, runID: runID,
            semanticReuse: semantics.reuseMetrics)
    }
}

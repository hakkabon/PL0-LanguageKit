import PL0Language

/// Compatibility names for recorded experiments; these alias the production
/// grammar runtime, while the independent oracle stays in this optional product.
public typealias PL0GrammarCSTTrial = PL0GrammarParser
public typealias PL0GrammarCSTTrialError = PL0GrammarParserError
public typealias PL0GrammarRecoveryTrialResult = PL0GrammarRecoveryResult
public typealias PL0GrammarCSTSession = PL0GrammarSession
public typealias PL0GrammarCSTSessionResult = PL0GrammarSessionResult

import PL0Language

/// Small experiment-only driver for the historical region-cache regressions.
/// Production documents use PL0LanguageSession and the native LL rule memo.
package actor PL0ReferenceLanguageSession {
    private var tokenizer = PL0IncrementalTokenizer()
    private var state = PL0ReferenceParserState(languageKit: .bundled)
    private let frontend = PL0ReferenceFrontend()

    package init() {}

    package func parse(_ snapshot: PL0Language.SourceSnapshot) -> ParseResult {
        let lexed = tokenizer.tokenize(snapshot)
        if !lexed.metrics.incremental {
            state = PL0ReferenceParserState(languageKit: .bundled)
        }
        let prepared = PL0PreparedFrontend(snapshot: snapshot, lexed: lexed.lexed,
            languageKit: .bundled, lexingNanoseconds: 0, lexMetrics: lexed.metrics)
        return frontend.parse(prepared, state: &state)
    }
}

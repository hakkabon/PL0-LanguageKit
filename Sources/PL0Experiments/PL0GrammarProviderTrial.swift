import PL0Language

/// The former internal selection now exercises the ordinary production provider.
package func makeGrammarLLProviderSession(languageKit: PL0LanguageKit = .bundled,
    documentURI: String = "language-document://pl0") -> PL0ProviderSession {
    PL0ProviderSession(languageKit: languageKit, documentURI: documentURI)
}

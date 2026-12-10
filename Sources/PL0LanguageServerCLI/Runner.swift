import Foundation
import PL0Language
import LanguageToolingLSP
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct Runner {
    static func main() async {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.elementsEqual(["--help"]) {
            print("pl0-language-server [--stdio]\nPL/0 definitions, diagnostics, recovery actions, references, safe rename, completion, hover and semantic tokens. See Docs/LanguageServer.md.")
            return
        }
        guard arguments.allSatisfy({ $0 == "--stdio" }) else {
            FileHandle.standardError.write(Data("Usage: pl0-language-server [--stdio]\n".utf8)); exit(2)
        }
        let server = ProviderLanguageServer(provider: PL0Provider(), name: "pl0-language-server",
            supportsDefinitions: true, recoveryReplacement: PL0Provider.recoveryReplacement, supportsReferences: true, supportsRename: true,
            features: .init(completion: true, hover: true, semanticTokens: true))
        exit(await LanguageServerStdio.run(process: { await server.process($0) },
                                          terminationStatus: { await server.terminationStatus }))
    }
}

import Foundation
import Testing
import IncrementalParsing
import LanguageTooling
import LanguageToolingLSP
import PL0Language

@MainActor
struct PL0RenameAndLSPTests {
    private func analyzed(_ source: String) async throws -> any LanguageToolingSession {
        let session = PL0Provider().makeToolingSession(documentURI: "untitled:pl0")
        _ = try await session.analyze(.init(text: source, revision: .init(1)), change: nil)
        return session
    }
    @Test func renameOnlyTouchesTheBoundDeclarationAndItsUses() async throws {
        let source = "var x; procedure p; var x; begin x := 2 end; begin x := 1; call p end."
        let session = try await analyzed(source)
        let edits = try await session.rename(at: .init(line: 0, character: 4), to: "outer")
        #expect(edits.count == 2)
        var changed = source as NSString
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            changed = changed.replacingCharacters(in: NSRange(location: edit.range.location, length: edit.range.length), with: edit.replacement) as NSString
        }
        #expect(changed as String == "var outer; procedure p; var x; begin x := 2 end; begin outer := 1; call p end.")
        #expect(try await session.references(at: .init(line: 0, character: 4), includeDeclaration: false).count == 1)
    }
    @Test func rejectsKeywordsDuplicatesAndSilentCapture() async throws {
        for (source, offset, name) in [
            ("var x; begin x := 1 end.", 4, "begin"),
            ("var x, y; begin x := y end.", 4, "y"),
            ("var x; procedure p; var y; begin x := y end; begin call p end.", 4, "y"),
            ("var x; procedure p; var y; begin y := x end; begin call p end.", 24, "x")
        ] {
            let session = try await analyzed(source)
            await #expect(throws: ToolingRenameError.self) {
                _ = try await session.rename(at: .init(line: 0, character: offset), to: name)
            }
        }
    }
    @Test(arguments: ["x", "longerName"])
    func unicodeRenameKeepsAscendingUTF16EditOrder(_ name: String) async throws {
        let source = "/*😀*/ var count; begin count := count + 1 end."
        let session = try await analyzed(source)
        let offsets = [11, 24, 33]
        let position = SourceLineMap(source).position(of: offsets[0])
        let edits = try await session.rename(at: position, to: name)
        #expect(edits == offsets.map {
            ToolingTextEdit(range: .init(location: $0, length: 5), replacement: name)
        })
    }

    @Test func unicodeRenameRejectsBindingCapture() async throws {
        let source = "/*😀*/ var x; procedure p; var y; begin x := y end; begin call p end."
        let session = try await analyzed(source)
        let position = SourceLineMap(source).position(of: (source as NSString).range(of: "x;").location)
        do {
            _ = try await session.rename(at: position, to: "y")
            Issue.record("Expected rename to reject binding capture")
        } catch let error as ToolingRenameError {
            #expect(error.reason == "The new name would capture or shadow another binding")
        }
    }

    private func call(_ server: ProviderLanguageServer, _ method: String, _ params: [String: Any], id: Int? = nil) async throws -> [[String: Any]] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        return try await server.process(JSONSerialization.data(withJSONObject: message)).map {
            try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
    }
    @Test func wireServicesUseTheSameProviderAndCurrentClientVersion() async throws {
        let server = ProviderLanguageServer(provider: PL0Provider(), name: "pl0", supportsDefinitions: true,
            recoveryReplacement: PL0Provider.recoveryReplacement, supportsReferences: true, supportsRename: true,
            features: .init(completion: true, hover: true, semanticTokens: true))
        let capabilities: [String: Any] = ["workspace": ["workspaceEdit": ["documentChanges": true]]]
        _ = try await call(server, "initialize", ["capabilities": capabilities], id: 1)
        _ = try await call(server, "textDocument/didOpen", ["textDocument": ["uri": "untitled:pl0", "languageId": "pl0", "version": 4, "text": "var x; begin x := 1 end."]])
        let features: [String: Any] = ["textDocument": ["uri": "untitled:pl0"], "position": ["line": 0, "character": 13]]
        let completed = try await call(server, "textDocument/completion", features, id: 8)
        let items = try #require((completed[0]["result"] as? [String: Any])?["items"] as? [[String: Any]])
        #expect(items.contains { $0["label"] as? String == "x" })
        let hover = try await call(server, "textDocument/hover", features, id: 9)
        #expect((hover[0]["result"] as? [String: Any])?["contents"] != nil)
        #expect((((hover[0]["result"] as? [String: Any])?["range"] as? [String: Any])?["start"] as? [String: Int])?["character"] == 13)
        let semantic = try await call(server, "textDocument/semanticTokens/full", features, id: 10)
        #expect(semantic[0]["error"] == nil)
        #expect(((semantic[0]["result"] as? [String: Any])?["data"] as? [Int])?.isEmpty == false)
        let references = try await call(server, "textDocument/references", ["textDocument": ["uri": "untitled:pl0"],
            "position": ["line": 0, "character": 4], "context": ["includeDeclaration": true]], id: 2)
        #expect((references[0]["result"] as? [Any])?.count == 2)
        let renamed = try await call(server, "textDocument/rename", ["textDocument": ["uri": "untitled:pl0"],
            "position": ["line": 0, "character": 4], "newName": "value"], id: 3)
        let result = try #require(renamed[0]["result"] as? [String: Any])
        let changes = try #require(result["documentChanges"] as? [[String: Any]])
        #expect((changes[0]["textDocument"] as? [String: Any])?["version"] as? Int == 4)
        #expect((changes[0]["edits"] as? [Any])?.count == 2)
    }
}

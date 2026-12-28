import IncrementalParsing
import LanguageTooling
import Testing
@testable import PL0Language

@Test func interveningEditCancelsPL0Rename() async throws {
    let gate = AnalysisGate()
    let provider = PL0ProviderSession(backend: PL0LanguageSession(), beforeRenamePublication: { await gate.pause() })
    let source = "var x; begin x := 1 end."
    let offset = 4
    let snapshot = IncrementalParsing.SourceSnapshot(text: source, revision: .init(1))
    let prefix = "/*😀*/ "
    let change = try SourceEdit(baseRevision: snapshot.revision, range: .zero,
                                replacement: prefix).applying(to: snapshot)
    _ = try await provider.analyze(snapshot, change: nil)
    let position = SourceLineMap(source).position(of: offset)
    let pending = Task { try await provider.rename(at: position, to: "total") }
    await gate.waitUntilPaused()
    do {
        _ = try await provider.analyze(change.after, change: change)
    } catch {
        await gate.resume()
        _ = await pending.result
        throw error
    }
    await gate.resume()
    await #expect(throws: CancellationError.self) { try await pending.value }

    let positionAfterEdit = SourceLineMap(change.after.text).position(of: offset + prefix.utf16.count)
    let result = try await provider.rename(at: positionAfterEdit, to: "total")
    #expect(result.map(\.range.location) == [4, 13].map { $0 + prefix.utf16.count })
}

private actor AnalysisGate {
    private var used = false
    private var paused: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func pause() async {
        guard !used else { return }
        used = true
        await withCheckedContinuation { continuation in
            paused = continuation
            observer?.resume()
            observer = nil
        }
    }

    func waitUntilPaused() async {
        if paused != nil { return }
        await withCheckedContinuation { observer = $0 }
    }

    func resume() {
        paused?.resume()
        paused = nil
    }
}

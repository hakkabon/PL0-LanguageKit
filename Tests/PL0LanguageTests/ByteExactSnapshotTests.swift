import Foundation
import IncrementalParsing
import PL0Language
import Testing

@Test func byteDifferentSnapshotsInvalidatePL0CachesAndEditBases() async throws {
    let original = IncrementalParsing.SourceSnapshot(text: "/*\u{e9}*/ var x; begin x := 1 end.")
    let alternate = IncrementalParsing.SourceSnapshot(text: "/*e\u{301}*/ var x; begin x := 1 end.")
    #expect(original == alternate)

    let session = PL0LanguageSession()
    _ = await session.analyze(original)
    let prepared = await session.prepared(for: alternate)
    #expect(prepared.sourceSnapshot.isByteExactMatch(to: alternate))

    func replace(_ digit: String, with replacement: String,
                 in snapshot: IncrementalParsing.SourceSnapshot) throws -> SourceChange {
        let range = (snapshot.text as NSString).range(of: digit)
        return try SourceEdit(baseRevision: snapshot.revision,
            range: .init(location: range.location, length: range.length),
            replacement: replacement).applying(to: snapshot)
    }

    let mismatched = try replace("1", with: "2", in: alternate)
    let fallback = await session.analyze(mismatched.after, change: mismatched)
    let fresh = await PL0LanguageSession().analyze(mismatched.after)
    #expect(!fallback.prepared.lexMetrics.incremental)
    #expect(!fallback.semantics.reuseMetrics.incremental)
    #expect(fallback.parse.diagnostics == fresh.parse.diagnostics)
    #expect(fallback.semantics.semanticTokens == fresh.semantics.semanticTokens)

    let valid = try replace("2", with: "3", in: mismatched.after)
    let reused = await session.analyze(valid.after, change: valid)
    #expect(reused.prepared.lexMetrics.incremental)
    #expect(reused.semantics.reuseMetrics.reusedReferenceCount > 0)

    let sameRevision = PL0LanguageSession()
    _ = await sameRevision.analyze(original)
    let reparsed = await sameRevision.analyze(alternate)
    #expect(reparsed.prepared.sourceSnapshot.isByteExactMatch(to: alternate))
}

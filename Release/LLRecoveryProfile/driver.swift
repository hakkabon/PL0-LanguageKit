import Foundation
import IncrementalParsing
import PL0Language
import PL0Experiments

let count = 750
let source = "const n=3; var x; begin " + (0..<count).map { $0 == 0 ? "x:=0" : "x:=x+n+\($0 % 10)" }.joined(separator: "; ") + " end."
let scenario = CommandLine.arguments.dropFirst().first ?? "missing-end"
let broken = scenario == "missing-end" ? source.replacingOccurrences(of: "end.", with: ".") : source.replacingOccurrences(of: "9 end.", with: " end.")
let base = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: source))
let input = PL0Frontend().prepare(IncrementalParsing.SourceSnapshot(text: broken, revision: .init(1)))
func say(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
say("PID \(ProcessInfo.processInfo.processIdentifier) scenario \(scenario)")
var session = PL0GrammarCSTSession()
for i in 0..<(Int(CommandLine.arguments.dropFirst(2).first ?? "24") ?? 24) {
    _ = try session.analyze(base)
    let start = ContinuousClock.now
    let result = try session.analyze(input)
    guard let analysis = result.analysis, !analysis.parse.diagnostics.isEmpty else { fatalError("Missing recovery analysis") }
    let elapsed = start.duration(to: .now).components
    say("recovery \(i) \(Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15) ms; rules \(result.evidence.nativeReuse?.reusedRules ?? 0)")
}

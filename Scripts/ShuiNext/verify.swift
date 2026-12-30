import Foundation
import CoreML
import ShuiShuiLogic

/// Replay T9Benchmark --pool-tsv with the same Swift packing and promotion rules as the keyboard.
@main
struct Replay {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let path = args.first, args.count >= 2 else { throw CocoaError(.fileNoSuchFile) }
        let source = URL(fileURLWithPath: path)
        let compiled = try MLModel.compileModel(at: source)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let model = try SentenceNetwork(url: compiled, computeUnits: .cpuOnly)
        _ = try model.predictNext([], context: "今天")
        for file in args.dropFirst() {
            let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n")
            var before = 0, after = 0, fixed = 0, broken = 0, evaluated = 0
            for line in lines {
                let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard cells.count >= 3 else { throw CocoaError(.fileReadCorruptFile) }
                let (context, target, local) = (cells[0], cells[1], cells[2])
                let pool = cells.dropFirst(3).enumerated().map { Candidate(index: $0.offset, text: $0.element) }
                var winner = local
                if pool.count > 1 {
                    guard pool[0].text == local else { throw CocoaError(.fileReadCorruptFile) }
                    evaluated += 1
                    winner = try autoreleasepool {
                        try model.rerank([pool[0]], pool: pool, context: context).first!.text
                    }
                }
                if local == target { before += 1 }
                if winner == target { after += 1 }
                if local != target && winner == target { fixed += 1 }
                if local == target && winner != target { broken += 1 }
            }
            print("\(file) rows=\(lines.count) eligible=\(evaluated) top1=\(before)->\(after) fixed=\(fixed) broken=\(broken)")
        }
    }
}

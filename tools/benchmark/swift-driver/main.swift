import Foundation

// Benchmark driver for issue #64: runs the real Swift extractor
// (HTMLText.articleBlocks) over one saved fixture and prints the blocks
// (H: = heading, P: = paragraph) plus the median extraction time.
// Usage: bench-swift <fixture.html> <url> [runs]
let args = CommandLine.arguments
guard args.count >= 3, let html = try? String(contentsOfFile: args[1], encoding: .utf8) else {
    FileHandle.standardError.write("usage: bench-swift <fixture> <url> [runs]\n".data(using: .utf8)!)
    exit(2)
}
let url = args[2]
let runs = args.count > 3 ? max(1, Int(args[3]) ?? 20) : 20
_ = HTMLText.articleBlocks(fromPage: html, url: url) // warm-up
var times: [Double] = []
var blocks: [ReaderBlock] = []
for _ in 0..<runs {
    let start = Date()
    blocks = HTMLText.articleBlocks(fromPage: html, url: url)
    times.append(Date().timeIntervalSince(start) * 1000)
}
times.sort()
print("MEDIAN_MS \(times[times.count / 2])")
for block in blocks {
    print("\(block.isHeading ? "H" : "P"): \(block.text)")
}

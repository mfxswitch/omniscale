// SPDX-License-Identifier: MIT
// Terminal entry point for the standalone ZIP only.
import Foundation

@main
struct BottleTool {
    static func execute() throws {
        let args = CommandLine.arguments
        func option(_ flag: String) -> String? {
            guard let index = args.firstIndex(of: flag), index+1 < args.count else { return nil }
            return args[index+1]
        }
        let flags = stride(from: 2, to: args.count, by: 2).map { args[$0] }
        guard [4, 6].contains(args.count), ["install","restore"].contains(args[1]),
              Set(flags).isSubset(of: ["--bottle", "--crossover"]), Set(flags).count == flags.count,
              let path = option("--bottle") else {
            throw InstallFailure("Usage: fsr4-bottle install|restore --bottle /path/to/cxbottle.conf [--crossover /path/to/CrossOver.app]")
        }
        let tools = URL(fileURLWithPath: args[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        let installer = BottleInstaller(tools: tools) { print($0) }
        let operation: BottleInstaller.Operation
        if args[1] == "install" {
            let app = option("--crossover").map { URL(fileURLWithPath: $0) } ?? SystemCheck.checkCrossOver().location
            guard let app else { throw InstallFailure("Choose a CrossOver app.") }
            operation = .install(app: app)
        } else {
            operation = .restore
        }
        try installer.execute(operation, bottle: URL(fileURLWithPath: path))
    }

    static func main() {
        do { try execute() }
        catch { print("CrossOver: \(error.localizedDescription)"); exit(1) }
    }
}

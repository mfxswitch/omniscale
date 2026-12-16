// SPDX-License-Identifier: MIT
import Foundation

// Run the Swift controller against the actual helper in a private package.
@main @MainActor
enum ManagerTest {
    static func main() async throws {
        let args = CommandLine.arguments
        let plugins = UpscalerPlugins(contents: URL(fileURLWithPath: args[1]))
        func waitForHelper() async throws {
            for _ in 0..<500 {
                if !plugins.busy { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            fatalError("Plugin helper did not finish")
        }
        plugins.refresh()
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.installed.isEmpty)
        plugins.inspect(URL(fileURLWithPath: args[2]))
        try await waitForHelper()
        let candidate = plugins.pending!
        precondition(candidate.plugin.adHoc == true && !candidate.plugin.available)
        precondition(plugins.installed.isEmpty)
        plugins.install(candidate)
        try await waitForHelper()
        let item = plugins.installed.first!
        precondition(item.issue == "weights" && item.mode == .plugin("model.a"))
        plugins.importWeights(for: item, from: URL(fileURLWithPath: args[3]))
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.plugin(for: item.mode)?.available == true)
        plugins.remove(item)
        try await waitForHelper()
        precondition(plugins.failure == nil && plugins.installed.isEmpty)
        print("Swift manager inspection, approval, weight import and removal passed")
    }
}

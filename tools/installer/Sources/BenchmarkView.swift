// SPDX-License-Identifier: MIT
import SwiftUI

@MainActor @Observable
private final class BenchmarkRun {
    struct Test: Hashable {
        let digest: String
        let height: Int
    }

    enum Result {
        case measured(Double), failed
    }

    var results: [Test: Result] = [:]
    var current: Test?
    var total = 0
    private var task: Task<Void, Never>?

    func start(_ models: [UpscalerPlugin], heights: [Int]) {
        guard task == nil, !models.isEmpty else { return }
        results.removeAll()
        total = models.count * heights.count
        task = Task {
            defer { current = nil; task = nil }
            for model in models {
                for height in heights {
                    guard !Task.isCancelled else { return }
                    let test = Test(digest: model.sha256, height: height)
                    current = test
                    let result = await measure(model, height)
                    guard !Task.isCancelled else { return }
                    results[test] = result
                }
            }
        }
    }

    func cancel() { task?.cancel() }

    private func measure(_ model: UpscalerPlugin, _ height: Int) async -> Result {
        let process = Process()
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        process.executableURL = contents.appendingPathComponent("Helpers/UpscalerBenchmark")
        process.arguments = [contents.appendingPathComponent("Resources/MFXSwitch").path,
                             model.modelID, model.sha256, String(height)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .failed }
        let timeout = Task {
            try await Task.sleep(for: .seconds(120))
            if process.isRunning { process.terminate() }
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await Task.detached {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      let ms = Double(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
                      ms.isFinite, ms > 0 else { return Result.failed }
                return Result.measured(ms)
            }.value
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

struct BenchmarkView: View {
    let plugins: UpscalerPlugins
    @State private var run = BenchmarkRun()
    private let heights = Chip.benchmarkHeights(for: Chip.name)
    private var models: [UpscalerPlugin] {
        plugins.installed.filter(\.isBenchmarkModel).sorted { $0.displayName < $1.displayName }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Upscaler Benchmark", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.title2.bold())
                Spacer()
                Text(verbatim: Chip.name).foregroundStyle(.secondary)
            }
            Text("Median GPU time per frame at 2× upscaling. Lower is better.")
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    Text("Upscaler")
                    ForEach(heights, id: \.self) { height in
                        Text(verbatim: height == 2160 ? "4K" : "\(height)p")
                            .frame(width: 90, alignment: .trailing)
                    }
                }.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Divider()
                ForEach(models) { model in
                    GridRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: model.displayName).fontWeight(.medium)
                            if !model.available {
                                Text(verbatim: model.status).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(heights, id: \.self) { height in
                            cell(model, height).frame(width: 90, alignment: .trailing)
                        }
                    }
                }
                if models.isEmpty {
                    Text("No upscalers available to benchmark.").gridCellColumns(heights.count + 1)
                }
            }
            .padding(16)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            Text("Each test runs 10 warm-up frames and measures 60 synthetic frames. Close games and other GPU-intensive apps for consistent results.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if run.current != nil {
                    ProgressView(value: Double(run.results.count), total: Double(run.total))
                    Text(verbatim: "\(run.results.count) / \(run.total)").monospacedDigit()
                    Button("Cancel") { run.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Spacer()
                    Button("Run Benchmark") { run.start(models.filter(\.available), heights: heights) }
                        .disabled(plugins.busy || !models.contains(where: \.available))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: heights.count == 3 ? 630 : 540)
        .onAppear { plugins.refresh() }
        .onDisappear { run.cancel() }
    }

    @ViewBuilder private func cell(_ model: UpscalerPlugin, _ height: Int) -> some View {
        let test = BenchmarkRun.Test(digest: model.sha256, height: height)
        if run.current == test {
            ProgressView().controlSize(.small)
        } else if let result = run.results[test] {
            switch result {
            case .measured(let ms):
                Text(verbatim: ms.formatted(.number.precision(.fractionLength(2))) + " ms")
                    .monospacedDigit().textSelection(.enabled)
            case .failed:
                Text("Failed").foregroundStyle(.red)
            }
        } else {
            Text(verbatim: "—").foregroundStyle(.tertiary)
        }
    }
}

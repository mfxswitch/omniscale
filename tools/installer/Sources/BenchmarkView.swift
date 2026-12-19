// SPDX-License-Identifier: MIT
import SwiftUI

@MainActor @Observable
private final class BenchmarkRun {
    struct Test: Hashable {
        let modelID: String
        let height: Int
    }

    enum Result {
        case measured(Double), failed
    }

    var results: [Test: Result] = [:]
    var current: Test?
    var total = 0
    var runningModels: [BenchmarkModel]?
    private var task: Task<Void, Never>?

    func start(_ models: [BenchmarkModel], heights: [Int]) {
        let available = models.filter(\.available).sorted { $0.mode == .system && $1.mode != .system }
        guard task == nil, !available.isEmpty else { return }
        runningModels = models
        results.removeAll()
        total = available.count * heights.count
        task = Task {
            defer { current = nil; runningModels = nil; task = nil }
            // Populate the 1080p comparison before measuring other resolutions.
            for height in heights.sorted(by: { $0 == 1080 && $1 != 1080 }) {
                for model in available {
                    guard !Task.isCancelled else { return }
                    let test = Test(modelID: model.id, height: height)
                    current = test
                    let result = await measure(model, height)
                    guard !Task.isCancelled else { return }
                    results[test] = result
                }
            }
        }
    }

    func cancel() { task?.cancel() }

    func time1080(_ model: BenchmarkModel) -> Double? {
        guard case .measured(let ms) = results[Test(modelID: model.id, height: 1080)] else { return nil }
        return ms
    }

    private func measure(_ model: BenchmarkModel, _ height: Int) async -> Result {
        let process = Process()
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        process.executableURL = contents.appendingPathComponent("Helpers/UpscalerBenchmark")
        if let plugin = model.plugin {
            process.arguments = [contents.appendingPathComponent("Resources/MFXSwitch").path,
                                 plugin.modelID, plugin.sha256, String(height)]
        } else {
            process.arguments = ["--metalfx", model.mode.rawValue, String(height)]
        }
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
    let library: NativeLibrary
    private var plugins: UpscalerPlugins { library.upscalers }
    @State private var run = BenchmarkRun()
    @State private var rateIndex = 2.0
    private var baseline: Int { BenchmarkModel.baselineRates[Int(rateIndex.rounded())] }
    private let heights = Chip.benchmarkHeights(for: Chip.name)
    private var models: [BenchmarkModel] {
        run.runningModels ?? BenchmarkModel.lineup(plugins.installed, selected: library.mode,
                                                   systemVariant: library.systemVariant)
    }

    var body: some View {
        let lineup = models
        let system = lineup.first { $0.mode == .system }
        let systemMS = system.flatMap { run.time1080($0) }
        let estimates = lineup.reduce(into: [String: Double]()) { values, model in
            if model.available, let systemMS, let ms = run.time1080(model) {
                values[model.id] = BenchmarkModel.estimatedFPS(baseline: baseline, systemMS: systemMS, upscalerMS: ms)
            }
        }
        let maximum = max(Double(baseline), estimates.values.max() ?? 0)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Upscaler Benchmark", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.title2.bold())
                Spacer()
                Text(verbatim: Chip.name).foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("FPS comparison").font(.headline)
                    Text("Select a target FPS for your default upscaler (\(library.systemVariant?.name ?? NativeMode.system.name)) to compare estimated frame rates.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                VStack(spacing: 2) {
                    Slider(value: $rateIndex, in: 0...2, step: 1) {
                        Text("System MetalFX frame rate")
                    }
                    .labelsHidden()
                    .accessibilityValue(Text(verbatim: "\(baseline) FPS"))
                    HStack(spacing: 0) {
                        ForEach(BenchmarkModel.baselineRates.indices, id: \.self) { index in
                            let fps = BenchmarkModel.baselineRates[index]
                            if index > 0 { Spacer() }
                            Button { rateIndex = Double(index) } label: {
                                Text(verbatim: "\(fps)").monospacedDigit()
                                    .fontWeight(fps == baseline ? .bold : .regular)
                                    .foregroundStyle(fps == baseline ? Color.accentColor : .secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 174)
            }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    Text("Upscaler")
                    ForEach(heights, id: \.self) { height in
                        Text(verbatim: height == 2160 ? "4K" : "\(height)p")
                            .frame(width: 90, alignment: .trailing)
                    }
                    Text("Relative FPS").frame(width: 174, alignment: .leading)
                }.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Divider()
                ForEach(lineup) { model in
                    GridRow {
                        VStack(alignment: .leading, spacing: 2) {
                            if model.mode == .system {
                                Text(verbatim: library.systemVariant?.name ?? model.displayName).fontWeight(.medium)
                                Text("Current system default").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(verbatim: model.displayName).fontWeight(.medium)
                            }
                            if let plugin = model.plugin, !plugin.available {
                                Text(verbatim: plugin.status).font(.caption).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(heights, id: \.self) { height in
                            cell(model, height).frame(width: 90, alignment: .trailing)
                        }
                        estimateBar(estimates[model.id], maximum: maximum, system: model.mode == .system)
                    }
                }
            }
            .padding(16)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text("Median GPU time per frame at 2× upscaling. Lower is better.")
                Text("Each test runs 10 warm-up frames and measures 60 synthetic frames. Close games and other GPU-intensive apps for consistent results.")
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if run.current != nil {
                    ProgressView(value: Double(run.results.count), total: Double(run.total))
                    Text(verbatim: "\(run.results.count) / \(run.total)").monospacedDigit()
                    Button("Cancel") { run.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Spacer()
                    Button("Run Benchmark") { run.start(models, heights: heights) }
                        .disabled(plugins.busy || library.probing)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: heights.count == 3 ? 840 : 730)
        .onAppear { plugins.refresh() }
        .onDisappear { run.cancel() }
    }

    private func estimateBar(_ fps: Double?, maximum: Double, system: Bool) -> some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let fps {
                    Capsule().fill(system ? Color.secondary : Color.accentColor)
                        .frame(width: 100 * fps / maximum)
                }
            }
            .frame(width: 100, height: 8)
            .accessibilityHidden(true)
            Text(verbatim: fps.map { $0.formatted(.number.precision(.fractionLength(1))) + " FPS" } ?? "—")
                .monospacedDigit().frame(width: 66, alignment: .trailing)
        }
    }

    @ViewBuilder private func cell(_ model: BenchmarkModel, _ height: Int) -> some View {
        let test = BenchmarkRun.Test(modelID: model.id, height: height)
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

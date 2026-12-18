import Foundation
import AppKit
import SwiftUI
import Darwin

/// Captured at the very start of `main.swift` so the launch measurement
/// includes Swift runtime startup and AppKit initialization.
var benchProcessStartTime = Date()

/// Reproducible performance measurements.
///
/// Headless: `Fledge --bench --mock http://127.0.0.1:18089/v1 [--rounds N]`
/// Launch probe (real GUI process, exits after the menu-bar icon is visible):
/// `Fledge --bench-launch`
/// GUI idle probe (real GUI process, exits after 2 s):
/// `Fledge --bench-idle`
/// Window lifecycle probe (open/close/reopen history window):
/// `Fledge --bench-window`
///
/// Every metric is printed as a single machine-readable line:
/// `BENCH <key> <value> <unit>`.
@MainActor
enum Bench {

    // MARK: - Process memory

    struct MemorySnapshot {
        let footprintBytes: UInt64
        let residentBytes: UInt64
        var footprintMB: Double { Double(footprintBytes) / (1024 * 1024) }
        var residentMB: Double { Double(residentBytes) / (1024 * 1024) }
    }

    nonisolated static func memorySnapshot() -> MemorySnapshot {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return MemorySnapshot(footprintBytes: 0, residentBytes: 0) }
        return MemorySnapshot(footprintBytes: UInt64(info.phys_footprint),
                              residentBytes: UInt64(info.resident_size))
    }

    nonisolated static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return 0 }
        if s.count % 2 == 1 { return s[s.count / 2] }
        return (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    // MARK: - Output helpers

    private static func emit(_ key: String, _ value: Double, unit: String, digits: Int = 2) {
        print("BENCH \(key) \(String(format: "%.\(digits)f", value)) \(unit)")
    }

    private static func emit(_ key: String, _ value: Int, unit: String) {
        print("BENCH \(key) \(value) \(unit)")
    }

    // MARK: - Launch / idle probes (driven by AppDelegate)

    static func markProcessStart() {
        benchProcessStartTime = Date()
    }

    /// Poll until the status item's window is visible, then report the time
    /// from process entry and exit. Used by `scripts/bench.sh` (cold launch).
    static func beginLaunchProbe(statusItem: NSStatusItem?) {
        let start = benchProcessStartTime
        let deadline = Date().addingTimeInterval(5)
        func probe() {
            let visible = statusItem?.button?.window?.isVisible == true
            if visible || Date() >= deadline {
                let ms = Date().timeIntervalSince(start) * 1000
                emit("launch_icon_ms", ms, unit: "ms")
                fflush(stdout)
                exit(visible ? 0 : 3)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { probe() }
        }
        DispatchQueue.main.async { probe() }
    }

    /// Real GUI process idle RSS after the app has settled for 2 s.
    static func beginIdleProbe() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            let snap = memorySnapshot()
            emit("gui_idle_footprint_mb", snap.footprintMB, unit: "MB")
            emit("gui_idle_rss_mb", snap.residentMB, unit: "MB")
            fflush(stdout)
            exit(0)
        }
    }

    // MARK: - Headless benchmark

    static func run(mockURL: String?, rounds: Int) -> Int32 {
        print("== Fledge bench ==")
        let repeatCount = max(1, min(10, rounds))
        // Touch AppKit so SwiftUI views can be laid out off-screen.
        _ = NSApplication.shared

        // Instantiate the model (settings/history already loaded, no writes) so
        // the idle footprint reflects the real app objects.
        let model = AppModel()
        let idle = memorySnapshot()
        emit("idle_footprint_mb", idle.footprintMB, unit: "MB")
        emit("idle_rss_mb", idle.residentMB, unit: "MB")

        guard let mockURL, !mockURL.isEmpty else {
            let onlyRender = measureHistoryRender(model: model, repeats: max(3, repeatCount))
            emit("history_render_100_ms", onlyRender.medianMs, unit: "ms")
            print("BENCH note 0 text")
            print("  (pass --mock http://127.0.0.1:<port>/v1 for SSE and memory benchmarks)")
            return 0
        }

        OverlayCenter.disabled = true
        // Warm up URLSession / Swift runtime before timed runs.
        _ = runSSEOnce(url: mockURL, chars: 200)

        var sseResults: [Int: Double] = [:]
        for chars in [1000, 2000, 4000] {
            var samples: [Double] = []
            var allOK = true
            var rawLen = 0
            for _ in 0..<repeatCount {
                let r = runSSEOnce(url: mockURL, chars: chars)
                samples.append(r.elapsedMs)
                if !r.ok || r.rawLength != chars { allOK = false }
                rawLen = r.rawLength
            }
            let med = median(samples)
            sseResults[chars] = med
            emit("sse_\(chars)_ms", med, unit: "ms")
            print("BENCH sse_\(chars)_ok \(allOK ? 1 : 0) flag")
            print("BENCH sse_\(chars)_raw_chars \(rawLen) chars")
            print("BENCH sse_\(chars)_samples \(samples.map { String(format: "%.1f", $0) }.joined(separator: ",")) ms")
        }
        if let a = sseResults[1000], let b = sseResults[4000], a > 0 {
            print("BENCH sse_4000_over_1000_x \(String(format: "%.2f", b / a)) x")
        }

        // Peak memory while a streaming task is running.
        let running = measureRunningPeak(url: mockURL)
        emit("running_peak_footprint_mb", running.peakFootprintMB, unit: "MB")
        emit("running_peak_rss_mb", running.peakResidentMB, unit: "MB")
        print("BENCH running_peak_ok \(running.ok ? 1 : 0) flag")

        // 20 consecutive tasks: memory before / after and duplicate callbacks.
        let many = runConsecutiveTasks(url: mockURL, count: 20)
        emit("tasks_20_footprint_delta_mb", many.footprintDeltaMB, unit: "MB")
        emit("tasks_20_rss_delta_mb", many.residentDeltaMB, unit: "MB")
        emit("tasks_20_avg_ms", many.avgMs, unit: "ms")
        print("BENCH tasks_20_finished \(many.finished) count")
        print("BENCH tasks_20_callbacks \(many.finishedCallbacks) count")
        print("BENCH tasks_20_after_footprint_mb \(String(format: "%.2f", many.afterFootprintMB)) MB")
        print("BENCH tasks_20_after_rss_mb \(String(format: "%.2f", many.afterResidentMB)) MB")

        // 100-history-entry render (measured last so its SwiftUI allocations do
        // not skew the idle / running / task memory numbers above).
        let render = measureHistoryRender(model: model, repeats: max(3, repeatCount))
        emit("history_render_100_ms", render.medianMs, unit: "ms")
        print("BENCH history_render_100_samples \(render.samples.map { String(format: "%.1f", $0) }.joined(separator: ",")) ms")
        model.sessions = []
        autoreleasepool {}

        OverlayCenter.disabled = false
        return 0
    }

    // MARK: - SSE stream timing

    private struct SSERun {
        let elapsedMs: Double
        let ok: Bool
        let rawLength: Int
        let errors: Int
    }

    private static func makeTempAudit() -> (AuditLog, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fledge-bench-audit-\(UUID().uuidString)", isDirectory: true)
        return (AuditLog(directory: dir), dir)
    }

    private static func resolvedModel(url: String) -> ResolvedModel {
        ResolvedModel(provider: ProviderCatalog.custom, modelId: "bench-model", modelName: "Bench",
                      baseURL: url, apiKey: "bench-key", vision: false, isDemo: false)
    }

    private static func benchSettings(audit: Bool) -> AppSettings {
        var s = AppSettings()
        s.confirmRisky = false
        s.mode = .dryRun
        s.auditEnabled = audit
        return s
    }

    private static func runSSEOnce(url: String, chars: Int) -> SSERun {
        let engine = AgentEngine()
        let (audit, dir) = makeTempAudit()
        defer { try? FileManager.default.removeItem(at: dir) }
        engine.audit = audit
        var finishNs: UInt64 = 0
        var outcome: TaskOutcome?
        var errors = 0
        engine.onEvent = { event in
            switch event {
            case .finished(let o):
                if outcome == nil {
                    finishNs = DispatchTime.now().uptimeNanoseconds
                    outcome = o
                }
            case .error:
                errors += 1
            default:
                break
            }
        }
        let req = EngineRequest(prompt: "bench-sse:\(chars)", resolved: resolvedModel(url: url),
                                mode: .dryRun, settings: benchSettings(audit: false),
                                screenshotData: nil, screenSummary: "bench")
        let t0 = DispatchTime.now().uptimeNanoseconds
        engine.run(req)
        let done = runUntil(timeout: 30) { outcome != nil }
        let elapsed = finishNs > t0 ? Double(finishNs - t0) / 1_000_000 : Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        return SSERun(elapsedMs: elapsed, ok: done && outcome == .done, rawLength: engine.rawOutput.count, errors: errors)
    }

    // MARK: - Running peak memory

    private struct RunningPeak {
        let peakFootprintMB: Double
        let peakResidentMB: Double
        let ok: Bool
    }

    private static func measureRunningPeak(url: String) -> RunningPeak {
        let engine = AgentEngine()
        let (audit, dir) = makeTempAudit()
        defer { try? FileManager.default.removeItem(at: dir) }
        engine.audit = audit
        var outcome: TaskOutcome?
        engine.onEvent = { event in
            if case .finished(let o) = event, outcome == nil { outcome = o }
        }
        let req = EngineRequest(prompt: "bench-slow", resolved: resolvedModel(url: url),
                                mode: .dryRun, settings: benchSettings(audit: false),
                                screenshotData: nil, screenSummary: "bench")
        let sampler = BenchMemorySampler()
        sampler.start()
        engine.run(req)
        let done = runUntil(timeout: 20) { outcome != nil }
        let (foot, res) = sampler.stop()
        return RunningPeak(peakFootprintMB: Double(foot) / (1024 * 1024),
                           peakResidentMB: Double(res) / (1024 * 1024),
                           ok: done && outcome == .done)
    }

    // MARK: - 20 consecutive tasks

    private struct ConsecutiveResult {
        let finished: Int
        let finishedCallbacks: Int
        let beforeFootprintMB: Double
        let beforeResidentMB: Double
        let afterFootprintMB: Double
        let afterResidentMB: Double
        let footprintDeltaMB: Double
        let residentDeltaMB: Double
        let avgMs: Double
    }

    private static func runConsecutiveTasks(url: String, count: Int) -> ConsecutiveResult {
        let engine = AgentEngine()
        let (audit, dir) = makeTempAudit()
        defer { try? FileManager.default.removeItem(at: dir) }
        engine.audit = audit
        var finishedCallbacks = 0
        var current: TaskOutcome?
        engine.onEvent = { event in
            if case .finished(let o) = event {
                finishedCallbacks += 1
                current = o
            }
        }
        let before = memorySnapshot()
        var finished = 0
        var totalMs = 0.0
        for i in 0..<count {
            current = nil
            let req = EngineRequest(prompt: "bench-quick \(i)", resolved: resolvedModel(url: url),
                                    mode: .dryRun, settings: benchSettings(audit: true),
                                    screenshotData: nil, screenSummary: "bench")
            let t0 = DispatchTime.now().uptimeNanoseconds
            engine.run(req)
            let ok = runUntil(timeout: 15) { current != nil }
            totalMs += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            if ok && current == .done { finished += 1 }
        }
        // Drain pending asynchronous audit writes / callbacks before sampling.
        _ = audit.recentText(maxBytes: 1024)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let after = memorySnapshot()
        return ConsecutiveResult(
            finished: finished,
            finishedCallbacks: finishedCallbacks,
            beforeFootprintMB: before.footprintMB,
            beforeResidentMB: before.residentMB,
            afterFootprintMB: after.footprintMB,
            afterResidentMB: after.residentMB,
            footprintDeltaMB: after.footprintMB - before.footprintMB,
            residentDeltaMB: after.residentMB - before.residentMB,
            avgMs: totalMs / Double(max(1, count))
        )
    }

    // MARK: - History rendering (100 entries)

    private struct RenderResult {
        let medianMs: Double
        let samples: [Double]
    }

    private static func makeHistoryRecords(_ count: Int) -> [TaskRecord] {
        let cal = Calendar.current
        let now = Date()
        var out: [TaskRecord] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let dayOffset = i % 3
            let started = cal.date(byAdding: .hour, value: -(dayOffset * 24 + i), to: now) ?? now
            let steps = (0..<3).map { j in
                StepRecord(index: j + 1, raw: "click \"按钮 \(i)-\(j)\"", kind: .click,
                           summary: "点击按钮 \(i)-\(j)", detail: "已点击", status: .done,
                           elapsedMs: 12 + j * 7)
            }
            let rec = TaskRecord(
                title: "示例任务 \(i + 1)：整理今天的文件",
                startedAt: started,
                duration: 3.2 + Double(i % 5),
                mode: i % 2 == 0 ? .dryRun : .background,
                modelLabel: "DeepSeek · deepseek-chat",
                answer: "任务已完成，共执行 3 个步骤，结果已保存在当前窗口。",
                outcome: .done,
                steps: steps,
                rawModelOutput: nil
            )
            out.append(rec)
        }
        return out
    }

    private static func renderHistoryOnce(model: AppModel) -> Double {
        autoreleasepool {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let host = NSHostingView(rootView: HistoryView(model: model))
            host.frame = NSRect(x: 0, y: 0, width: 880, height: 580)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
            }
            let t1 = DispatchTime.now().uptimeNanoseconds
            window.contentView = nil
            window.orderOut(nil)
            return Double(t1 - t0) / 1_000_000
        }
    }

    private static func measureHistoryRender(model: AppModel, repeats: Int) -> RenderResult {
        model.sessions = makeHistoryRecords(100)
        _ = renderHistoryOnce(model: model) // warm-up
        var samples: [Double] = []
        for _ in 0..<repeats { samples.append(renderHistoryOnce(model: model)) }
        return RenderResult(medianMs: median(samples), samples: samples)
    }
}

/// Samples process memory on a background queue and records the peaks.
final class BenchMemorySampler {
    private let lock = NSLock()
    private var peakFoot: UInt64 = 0
    private var peakRes: UInt64 = 0
    private var stopped = false

    func start() {
        let s = Bench.memorySnapshot()
        lock.lock()
        peakFoot = s.footprintBytes
        peakRes = s.residentBytes
        stopped = false
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let self {
                self.lock.lock()
                let done = self.stopped
                self.lock.unlock()
                if done { break }
                let snap = Bench.memorySnapshot()
                self.lock.lock()
                if snap.footprintBytes > self.peakFoot { self.peakFoot = snap.footprintBytes }
                if snap.residentBytes > self.peakRes { self.peakRes = snap.residentBytes }
                self.lock.unlock()
                usleep(15_000)
            }
        }
    }

    func stop() -> (footprint: UInt64, resident: UInt64) {
        lock.lock()
        stopped = true
        let f = peakFoot
        let r = peakRes
        lock.unlock()
        return (f, r)
    }
}


/// Weak reference box used by the window-close probe.
final class BenchWeakRef<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}

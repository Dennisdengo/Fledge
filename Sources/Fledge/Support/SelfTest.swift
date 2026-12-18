import Foundation
import AppKit
import AVFoundation
import CoreImage
import CoreVideo

/// Headless self-test: `Fledge --selftest [--mock http://127.0.0.1:18089/v1]`.
/// Verifies parser, safety gate, provider catalog, settings persistence and
/// (with a mock OpenAI-compatible SSE server) the streaming client + agent loop.
@MainActor
enum SelfTest {
    private static var failures = 0

    private static func check(_ cond: Bool, _ name: String, _ info: String = "") {
        if cond {
            print("  PASS  \(name)")
        } else {
            failures += 1
            print("  FAIL  \(name)\(info.isEmpty ? "" : " — \(info)")")
        }
    }

    static func run(mockURL: String?) -> Int32 {
        failures = 0
        print("== \(Loc.brand) self-test ==")
        testParser()
        testGate()
        testProviders()
        testSettings()
        testAudit()
        testContext()
        testLocalization()
        testHotkeysAndSpeech()
        testStreamingAndPersistence()
        testLocator()
        testVisionOCR()
        testBrandAssets()
        testVersion()
        testVoiceEngine()
        testPointerParser()
        testCamera()
        testEditingShortcuts()
        testLocalVoice()
        if let mockURL {
            testMock(url: mockURL)
            testEngine(url: mockURL)
            testEngineMultiRound(url: mockURL)
            testEngineFailureFeedback(url: mockURL)
            testEngineIdleStop(url: mockURL)
            testEngineImageBudget(url: mockURL)
            testEngineAXContext(url: mockURL)
            testEngineCancellation(url: mockURL)
            testConfirmationFlow(url: mockURL)
            testModelAPIDiscovery(url: mockURL)
            testAppModelLifecycle(url: mockURL)
            testContextMemory(url: mockURL)
            testCameraAnalysis(url: mockURL)
        } else {
            print("  SKIP  mock tests (pass --mock http://127.0.0.1:18089/v1)")
        }
        print(failures == 0 ? "== ALL PASS ==" : "== FAILURES: \(failures) ==")
        return failures == 0 ? 0 : 1
    }

    private static func testBrandAssets() {
        print("[branding]")
        check(BrandAssets.mark != nil, "brand mark bundled", Bundle.main.resourcePath ?? "no bundle")
        check(BrandAssets.statusTemplate != nil && BrandAssets.statusTemplate?.isTemplate == true, "status template bundled")
        check(BrandAssets.statusTemplate?.size == NSSize(width: 18, height: 18), "status template is 18pt", "\(String(describing: BrandAssets.statusTemplate?.size))")
    }

    private static func testVersion() {
        print("[version]")
        let v = Diagnostics.fallbackVersion
        let parts = v.split(separator: ".", omittingEmptySubsequences: false)
        let semver = parts.count == 3 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isNumber }
        }
        check(semver, "fallback version is semver", "fallback=\(v)")
        check(Diagnostics.appVersion == v, "bundle version matches compiled version (single source)",
              "bundle=\(Diagnostics.appVersion) compiled=\(v)")
        check(Diagnostics.versionLabel == "v\(v)", "version label derived from version",
              "label=\(Diagnostics.versionLabel)")
    }

    private static func testVoiceEngine() {
        print("[voice engine]")
        check(AppSettings().voiceEngineKind == .local, "default speech engine is local open-source models")
        check(VoiceEngineKind.effective(nil) == .local
              && VoiceEngineKind.effective("unknown") == .local
              && VoiceEngineKind.effective("system") == .system,
              "engine parsing defaults unknown/missing values to local")
        var defaults = AppSettings()
        defaults.voiceEngine = nil
        if let data = try? JSONEncoder().encode(defaults), let json = String(data: data, encoding: .utf8) {
            check(!json.contains("voiceEngine"), "default settings omit voiceEngine so old JSON decodes as local")
            if let back = try? JSONDecoder().decode(AppSettings.self, from: data) {
                check(back.voiceEngineKind == .local, "decoded settings keep the local default",
                      "engine=\(back.voiceEngineKind.rawValue)")
            } else {
                check(false, "decoded settings keep the local default", "decode failed")
            }
        } else {
            check(false, "default settings omit voiceEngine so old JSON decodes as local", "encode failed")
            check(false, "decoded settings keep the local default", "encode failed")
        }
        if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                   channels: 2, interleaved: false),
           let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4800) {
            buf.frameLength = 4800
            if let ch = buf.floatChannelData {
                for c in 0..<2 {
                    for i in 0..<4800 { ch[c][i] = 0.5 }
                }
            }
            let pcm = SpeechManager.pcm16kMono(from: buf)
            check(pcm?.count == 3200, "local ASR converts 48 kHz stereo 100 ms to 16 kHz mono Int16",
                  "bytes=\(pcm?.count ?? -1)")
            if let pcm, pcm.count >= 2 {
                let sample = pcm.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int16.self) }
                check(abs(Int(sample) - 16384) <= 2, "local ASR PCM level conversion",
                      "sample=\(sample)")
            } else {
                check(false, "local ASR PCM level conversion", "no PCM produced")
            }
        } else {
            check(false, "local ASR converts 48 kHz stereo 100 ms to 16 kHz mono Int16", "no audio format")
            check(false, "local ASR PCM level conversion", "no audio format")
        }
    }

    // MARK: Pointer & speech command parsing

    private static func testPointerParser() {
        print("[pointer parser]")
        let move = CommandParser.parse("move 640 360")
        check(move?.kind == .move, "move command parsed", "\(String(describing: move))")
        let mp = move.flatMap { CommandParser.coordinatePoint(from: $0.arg) }
        check(mp?.x == 640 && mp?.y == 360, "move coordinates", "\(String(describing: mp))")

        let moveZh = CommandParser.parse("移动鼠标到 512 288")
        let mz = moveZh.flatMap { CommandParser.coordinatePoint(from: $0.arg) }
        check(moveZh?.kind == .move && mz?.x == 512 && mz?.y == 288, "zh move command", "\(String(describing: moveZh))")

        let clickXY = CommandParser.parse("click 120, 340")
        check(clickXY?.kind == .click, "coordinate click parsed", "\(String(describing: clickXY))")
        let cp = clickXY.flatMap { CommandParser.coordinatePoint(from: $0.arg) }
        check(cp?.x == 120 && cp?.y == 340, "coordinate click point", "\(String(describing: cp))")

        let quoted = CommandParser.parse("click \"发送\"")
        check(quoted.flatMap { CommandParser.coordinatePoint(from: $0.arg) } == nil, "quoted click stays text-based")

        let dbl = CommandParser.parse("double-click 80 90")
        let dblP = dbl.flatMap { CommandParser.coordinatePoint(from: $0.arg) }
        check(dbl?.kind == .doubleclick && dblP?.x == 80 && dblP?.y == 90, "coordinate double-click", "\(String(describing: dbl))")

        let rclick = CommandParser.parse("rightclick 88 99")
        check(rclick?.kind == .rightclick && rclick.flatMap { CommandParser.coordinatePoint(from: $0.arg) }?.y == 99, "coordinate right-click", "\(String(describing: rclick))")

        let drag = CommandParser.parse("drag 300 400 700 520")
        let dp = drag.flatMap { CommandParser.dragPoints(from: $0.arg) }
        check(drag?.kind == .drag && dp?.0 == CGPoint(x: 300, y: 400) && dp?.1 == CGPoint(x: 700, y: 520), "coordinate drag parsed", "\(String(describing: drag))")

        let dragZh = CommandParser.parse("拖拽 10 20 30 40")
        check(dragZh?.kind == .drag && CommandParser.dragPoints(from: dragZh?.arg ?? "")?.1 == CGPoint(x: 30, y: 40), "zh drag parsed", "\(String(describing: dragZh))")

        let dragText = CommandParser.parse("drag \"项目计划\" to \"归档文件夹\"")
        let dl = dragText.flatMap { CommandParser.dragLocators(from: $0.arg) }
        check(dragText?.kind == .drag && dl?.0 == "项目计划" && dl?.1 == "归档文件夹", "text drag parsed", "\(String(describing: dragText))")

        let zhSummary = CommandParser.summary(for: ParsedCommand(kind: .move, arg: "640 360", raw: "move 640 360"))
        check(zhSummary.contains("移动鼠标") && zhSummary.contains("640"), "zh move summary", zhSummary)
        let dragSummary = CommandParser.summary(for: ParsedCommand(kind: .drag, arg: "300 400 700 520", raw: "drag 300 400 700 520"))
        check(dragSummary.contains("拖拽"), "zh drag summary", dragSummary)

        let prompt = PromptBuilder.system(req: EngineRequest(prompt: "test", resolved: makeTestResolved(), mode: .drive, settings: AppSettings(), screenshotData: nil, screenSummary: "主屏幕：1728 × 1117 点"))
        check(prompt.contains("move x y") && prompt.contains("drag x1 y1 x2 y2") && prompt.contains("click x y"), "prompt teaches pointer commands")
        check(prompt.contains("1728") || prompt.contains("screen context") || prompt.contains("屏幕上下文"), "prompt explains coordinates")
    }

    // MARK: Local speech runtime (Kokoro TTS + streaming Zipformer ASR)

    private static func testLocalVoice() {
        print("[local voice]")
        guard LocalVoice.installed else {
            print("  SKIP  local voice runtime not installed (run scripts/setup_voice.py)")
            return
        }
        let voice = LocalVoice.shared
        let english = Loc.isEnglish
        let locale = english ? "en-US" : "zh-CN"
        let phrase = english ? "Hello, this is the local Fledge voice test." : "你好，这是初羽的本地语音测试。"

        // --- TTS ---
        var audio = Data()
        var sr = 0.0
        var ttsDone = false
        var ttsError: String?
        var firstChunkDelay = -1.0
        let t0 = Date()
        voice.onTTSAudio = { _, pcm, rate, _ in
            if firstChunkDelay < 0 { firstChunkDelay = Date().timeIntervalSince(t0) * 1000 }
            sr = rate
            audio.append(pcm)
        }
        voice.onTTSDone = { _, _, _, _ in ttsDone = true }
        voice.onTTSCancelled = { _ in ttsDone = true }
        voice.onTTSFailure = { _, msg in ttsError = msg; ttsDone = true }
        let reqId = voice.speak(text: phrase, locale: locale, speed: 1.0)
        check(reqId != nil, "local TTS request accepted")
        let streamed = runUntil(timeout: 30) { ttsDone }
        check(streamed && ttsError == nil, "local TTS finished streaming", ttsError ?? "timeout")
        let dur = sr > 0 ? Double(audio.count / 2) / sr : 0
        check(audio.count > 16000 && dur > 0.6, "local TTS produced speech audio", "bytes=\(audio.count) sr=\(sr) dur=\(String(format: "%.2f", dur))s")
        print(String(format: "  INFO  tts first chunk %.0f ms, %.2f s audio, sr %.0f", firstChunkDelay, dur, sr))

        // --- Streaming ASR fed with the synthesized speech (24k -> 16k mono Int16) ---
        let pcm16 = resampleInt16(audio, from: sr > 0 ? sr : 24000, to: 16000)
        var partials = 0
        var finalText = ""
        var asrDone = false
        var asrError: String?
        voice.onASRPartial = { _, text in if !text.isEmpty { partials += 1 } }
        voice.onASRFinal = { _, text, _ in finalText = text; asrDone = true }
        voice.onASRSilence = { _ in asrDone = true }
        voice.onASRFailure = { _, msg in asrError = msg; asrDone = true }
        guard let asrId = voice.startASR(locale: locale) else {
            check(false, "local ASR session accepted", asrError ?? "nil id")
            return
        }
        var offset = 0
        let chunkBytes = 3200
        while offset < pcm16.count {
            let end = min(offset + chunkBytes, pcm16.count)
            voice.sendAudio(pcm16.subdata(in: offset..<end), id: asrId)
            offset = end
            RunLoop.current.run(until: Date().addingTimeInterval(0.012))
        }
        voice.stopASR(id: asrId)
        let recognized = runUntil(timeout: 8) { asrDone }
        check(recognized && asrError == nil, "local ASR returned final result", asrError ?? "timeout")
        check(partials > 0, "local ASR emitted streaming partials", "partials=\(partials)")
        let clean = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        check(!clean.isEmpty, "local ASR transcribed synthesized speech", "got \(clean.debugDescription)")

        // Content overlap check (punctuation may differ).
        func norm(_ s: String) -> String {
            String(s.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let a = norm(phrase), b = norm(clean)
        let hits = b.filter { a.contains($0) }.count
        let ratio = b.isEmpty ? 0 : Double(hits) / Double(b.count)
        check(ratio >= 0.6, "recognized text matches spoken phrase", "ratio=\(String(format: "%.2f", ratio)) heard=\(clean)")

        // Reset the callbacks so we don't hold state from the test.
        voice.onTTSAudio = nil
        voice.onTTSDone = nil
        voice.onTTSCancelled = nil
        voice.onTTSFailure = nil
        voice.onASRPartial = nil
        voice.onASRFinal = nil
        voice.onASRSilence = nil
        voice.onASRFailure = nil
    }

    /// Linear resample of mono Int16 PCM between sample rates.
    static func resampleInt16(_ data: Data, from srcRate: Double, to dstRate: Double) -> Data {
        let n = data.count / 2
        guard n > 1, srcRate > 0, dstRate > 0 else { return Data() }
        let ratio = srcRate / dstRate
        let outCount = Int(Double(n) / ratio)
        var out = [Int16](repeating: 0, count: outCount)
        data.withUnsafeBytes { raw in
            for i in 0..<outCount {
                let pos = Double(i) * ratio
                let i0 = Int(pos)
                let i1 = min(i0 + 1, n - 1)
                let frac = pos - Double(i0)
                let s0 = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i0 * 2, as: Int16.self)))
                let s1 = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i1 * 2, as: Int16.self)))
                out[i] = Int16(max(-32768, min(32767, (s0 + (s1 - s0) * frac).rounded())))
            }
        }
        return out.withUnsafeBytes { Data($0) }
    }

    // MARK: Parser

    private static func testParser() {
        print("[parser]")
        let click = CommandParser.parse("click \"搜索框\"")
        check(click?.kind == .click && click?.arg == "搜索框", "english click + quotes", "\(String(describing: click))")

        let zh = CommandParser.parse("点击 “发送” ")
        check(zh?.kind == .click && zh?.arg == "发送", "chinese verb + curly quotes", "\(String(describing: zh))")

        let scroll = CommandParser.parse("scroll down 3")
        check(scroll?.kind == .scroll && scroll?.arg == "down" && scroll?.amount == 3, "scroll down 3", "\(String(describing: scroll))")

        let wait = CommandParser.parse("wait 1.5")
        check(wait?.kind == .wait && wait?.amount == 1500, "wait 1.5", "\(String(describing: wait))")

        let typed = CommandParser.parse("- type \"hello world\"")
        check(typed?.kind == .type && typed?.arg == "hello world", "bullet stripped", "\(String(describing: typed))")

        let numbered = CommandParser.parse("1. press cmd+return")
        check(numbered?.kind == .press && numbered?.arg == "cmd+return", "numbered list stripped", "\(String(describing: numbered))")

        let chat = CommandParser.parse("好的，我来帮你完成这个任务。")
        check(chat == nil, "plain chatter ignored", "\(String(describing: chat))")

        var buffer = "click a\ntype b\nsay hel"
        let lines = CommandParser.drainLines(from: &buffer)
        check(lines == ["click a", "type b"] && buffer == "say hel", "drain complete lines keeps tail", "\(lines) tail=\(buffer)")

        let done = CommandParser.parse("done \"全部完成\"")
        check(done?.kind == .done && done?.arg == "全部完成", "done", "\(String(describing: done))")
    }

    // MARK: Layered locator (pure matching / coordinates / fallback policy)

    private static func testLocator() {
        print("[layered locator]")
        let original = Loc.lang
        defer { Loc.lang = original }

        // Pure normalisation + match tiers.
        check(TextMatcher.normalize("  Ｓａｖｅ　Ａｓ  ") == TextMatcher.normalize("save as")
              && TextMatcher.normalize("保存 文件") == "保存文件",
              "normalize ignores case/whitespace/full-width",
              "\(TextMatcher.normalize("  Ｓａｖｅ　Ａｓ  ").debugDescription)")
        check(TextMatcher.matchKind(text: "Save", query: "Save") == .exact
              && TextMatcher.matchKind(text: "Save", query: "save") == .normalizedExact,
              "exact and normalised layers stay distinct",
              "\(String(describing: TextMatcher.matchKind(text: "Save", query: "save")))")
        check(TextMatcher.matchKind(text: "ＡＢＣ　１２３", query: "abc123") == .normalizedExact
              && TextMatcher.matchKind(text: "保存文件", query: "保存") == .prefix
              && TextMatcher.matchKind(text: "另存为文件", query: "文件") == .contains,
              "normalised equality and prefix/contains classified",
              "\(String(describing: TextMatcher.matchKind(text: "ＡＢＣ　１２３", query: "abc123")))")
        let weighted = TextMatcher.strongestMatch(query: "Save", weightedTexts: [("Save As", 60), ("Save", 40)])
        check(weighted?.kind == .exact && weighted?.label == "Save",
              "exact attribute beats higher-weight prefix",
              "\(String(describing: weighted))")
        let flat = TextMatcher.bestIndex(query: "另存", labels: ["文件另存为", "另存为文件"])
        check(flat?.index == 1 && flat?.kind == .prefix, "prefix beats contains across labels", "\(String(describing: flat))")
        let normalizedPick = TextMatcher.bestIndex(query: "save", labels: ["Save As Copy", "Save", "Save As"])
        check(normalizedPick?.index == 1 && normalizedPick?.kind == .normalizedExact,
              "normalised equality beats prefix/contains", "\(String(describing: normalizedPick))")

        // OCR picking.
        let ocrItems = [
            OCRTextItem(text: "保存文件", boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05), confidence: 0.99),
            OCRTextItem(text: "保存", boundingBox: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.05), confidence: 0.70),
            OCRTextItem(text: "取消", boundingBox: CGRect(x: 0.7, y: 0.5, width: 0.1, height: 0.05), confidence: 0.95)
        ]
        let ocrPick = OCRMatcher.bestMatch(query: "保存", items: ocrItems)
        check(ocrPick?.index == 1 && ocrPick?.kind == .exact,
              "OCR matcher prefers exact match over prefix", "\(String(describing: ocrPick))")
        check(OCRMatcher.bestMatch(query: "删除", items: ocrItems) == nil, "OCR matcher reports no match")
        let lowConf = [OCRTextItem(text: "保存", boundingBox: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.05), confidence: 0.01)]
        check(OCRMatcher.bestMatch(query: "保存", items: lowConf) == nil, "OCR matcher ignores low-confidence text")

        // Coordinate conversion: standard, Retina, multi-display.
        let standard = OCRCoordinateMapper.displayRect(
            visionBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
            imageSize: CGSize(width: 1000, height: 500),
            displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500)
        )
        let standardOK: Bool = {
            guard let r = standard else { return false }
            return abs(r.minX - 100) < 0.001 && abs(r.minY - 200) < 0.001
                && abs(r.width - 300) < 0.001 && abs(r.height - 200) < 0.001
        }()
        check(standardOK, "vision box maps to top-left points", "\(String(describing: standard))")
        let retinaBox = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        let retinaPoint = OCRCoordinateMapper.displayPoint(
            visionBox: retinaBox, imageSize: CGSize(width: 2560, height: 1600),
            displayFrame: CGRect(x: 0, y: 0, width: 1280, height: 800)
        )
        let oneXPoint = OCRCoordinateMapper.displayPoint(
            visionBox: retinaBox, imageSize: CGSize(width: 1280, height: 800),
            displayFrame: CGRect(x: 0, y: 0, width: 1280, height: 800)
        )
        check(retinaPoint == CGPoint(x: 640, y: 300) && retinaPoint == oneXPoint,
              "Retina pixel size maps to the same display points", "\(String(describing: retinaPoint))")
        let mainFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rightScreen = ScreenGeometry.topLeftFrame(
            nsFrame: CGRect(x: 1440, y: 0, width: 1000, height: 500), mainFrame: mainFrame
        )
        let leftScreen = ScreenGeometry.topLeftFrame(
            nsFrame: CGRect(x: -800, y: 0, width: 800, height: 600), mainFrame: mainFrame
        )
        check(rightScreen == CGRect(x: 1440, y: 400, width: 1000, height: 500)
              && leftScreen == CGRect(x: -800, y: 300, width: 800, height: 600),
              "secondary displays map into top-left global space",
              "right=\(rightScreen) left=\(leftScreen)")
        let secondaryPoint = OCRCoordinateMapper.displayPoint(
            visionBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
            imageSize: CGSize(width: 2000, height: 1000), displayFrame: rightScreen
        )
        check(secondaryPoint == CGPoint(x: 1940, y: 650),
              "OCR point includes display origin offset", "\(String(describing: secondaryPoint))")
        check(OCRCoordinateMapper.displayPoint(
                visionBox: CGRect(x: 0.2, y: 0.2, width: 0, height: 0.1),
                imageSize: CGSize(width: 1000, height: 500),
                displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 500)
              ) == nil, "invalid vision box rejected")

        // Layered fallback policy: OCR must not run on the accessibility path.
        var ocrCalls = 0
        var axOutcome: String?
        var ocrOutcome: String?
        var noneOutcome = false
        var callsAfterAX = -1
        var done = false
        Task { @MainActor in
            let first = await LayeredFallback.resolve(
                ax: { Optional("ax-hit") },
                fallback: { () async -> String? in ocrCalls += 1; return "ocr-hit" }
            )
            if case .first(let v) = first { axOutcome = v }
            callsAfterAX = ocrCalls
            let second = await LayeredFallback.resolve(
                ax: { nil as String? },
                fallback: { () async -> String? in ocrCalls += 1; return "ocr-hit" }
            )
            if case .fallback(let v) = second { ocrOutcome = v }
            let third = await LayeredFallback.resolve(
                ax: { nil as String? },
                fallback: { () async -> String? in nil }
            )
            if case .none = third { noneOutcome = true }
            done = true
        }
        _ = runUntil(timeout: 5) { done }
        check(axOutcome == "ax-hit" && callsAfterAX == 0, "AX hit skips OCR entirely", "ax=\(String(describing: axOutcome)) calls=\(callsAfterAX)")
        check(ocrOutcome == "ocr-hit" && ocrCalls == 1 && noneOutcome, "OCR runs only after AX miss", "ocr=\(String(describing: ocrOutcome)) calls=\(ocrCalls)")

        // Explicit bilingual failure reasons.
        Loc.lang = .zh
        let zhMiss = LocateFailure.make(.ocrMiss, query: "保存", ocrCount: 3, axStatus: .noMatch).message
        check(zhMiss.contains("没有找到「保存」") && zhMiss.contains("OCR 已识别 3 段文字") && zhMiss.contains("辅助功能文本匹配未找到"),
              "zh failure explains AX + OCR miss", zhMiss)
        let zhDenied = LocateFailure.make(.screenRecordingDenied, query: "保存", axStatus: .notTrusted).message
        check(zhDenied.contains("屏幕录制未授权") && zhDenied.contains("辅助功能未授权"),
              "zh failure names missing permissions", zhDenied)
        Loc.lang = .en
        let enMiss = LocateFailure.make(.ocrMiss, query: "保存", ocrCount: 3, axStatus: .noMatch).message
        check(enMiss.contains("Couldn’t locate “保存”") && enMiss.contains("OCR recognised 3 text segments") && enMiss.contains("accessibility text lookup found no match"),
              "en failure explains AX + OCR miss", enMiss)
        let enDenied = LocateFailure.make(.screenRecordingDenied, query: "保存", axStatus: .notTrusted).message
        check(enDenied.contains("Screen Recording") && enDenied.contains("Accessibility is not authorised"),
              "en failure names missing permissions", enDenied)
        let emptyMessage = LocateFailure.make(.emptyTarget, query: " ").message
        check(!emptyMessage.isEmpty && (emptyMessage.contains("定位目标为空") || emptyMessage.contains("locate target is empty")),
              "empty locate target fails explicitly", emptyMessage)
    }

    private static func renderTextImage(_ text: String) -> CGImage? {
        let w = 900
        let h = 260
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let font = NSFont(name: "PingFang SC", size: 88) ?? NSFont.systemFont(ofSize: 88)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        (text as NSString).draw(at: NSPoint(x: 50, y: 70), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func testVisionOCR() {
        print("[vision ocr]")
        guard let image = renderTextImage("保存 Save") else {
            check(false, "rendered OCR test image")
            return
        }
        var items: [OCRTextItem]?
        var done = false
        Task { @MainActor in
            items = await VisionOCR.recognizeText(in: image)
            done = true
        }
        // First Vision request in a process can spend ~20s loading the model.
        let finished = runUntil(timeout: 60) { done }
        check(finished, "vision ocr request finished")
        let joined = (items ?? []).map { TextMatcher.normalize($0.text) }.joined(separator: " ")
        check((items ?? []).count >= 1, "vision ocr returned text items", "items=\((items ?? []).count)")
        check(joined.contains("保存") || joined.contains("save"),
              "vision ocr reads Chinese/English text", "joined=\(joined.debugDescription)")
    }

    // MARK: Safety gate

    private static func testGate() {
        print("[safety]")
        let original = Loc.lang
        defer { Loc.lang = original }
        Loc.lang = .zh

        let normal = ParsedCommand(kind: .click, arg: "搜索框", raw: "click \"搜索框\"")
        let risky = ParsedCommand(kind: .click, arg: "发送邮件按钮", raw: "click \"发送邮件按钮\"")
        let danger = ParsedCommand(kind: .type, arg: "sudo rm -rf /", raw: "type \"sudo rm -rf /\"")
        func typeCmd(_ text: String) -> ParsedCommand {
            ParsedCommand(kind: .type, arg: text, raw: "type \"\(text)\"")
        }
        func denied(_ text: String, mode: AgentMode = .background, allowDrive: Bool = false, confirmRisky: Bool = true, session: Set<SafetyCategory> = []) -> Bool {
            if case .deny = SafetyGate.evaluate(typeCmd(text), mode: mode, allowDrive: allowDrive, confirmRisky: confirmRisky, sessionAllowed: session) { return true }
            return false
        }
        func confirmOf(_ cmd: ParsedCommand, mode: AgentMode = .background, allowDrive: Bool = false, confirmRisky: Bool = true, session: Set<SafetyCategory> = [], secure: Bool = false) -> (SafetyCategory, String)? {
            if case .confirm(let category, let reason) = SafetyGate.evaluate(cmd, mode: mode, allowDrive: allowDrive, confirmRisky: confirmRisky, sessionAllowed: session, isSecureField: secure) {
                return (category, reason)
            }
            return nil
        }

        // Normalisation + existing guarantees (not relaxed).
        check(SafetyGate.normalize("  RM\t -RF   /tmp  ") == "rm -rf /tmp"
              && SafetyGate.normalize("CURL  |  SH") == "curl|sh"
              && SafetyGate.normalize("SEND\n  MAIL") == "send mail",
              "normalize lowercases and collapses whitespace/pipes",
              "\(SafetyGate.normalize("  RM\t -RF   /tmp  ").debugDescription)")
        check(SafetyGate.evaluate(normal, mode: .dryRun, allowDrive: false, confirmRisky: true) == .allow, "dry-run always allow")
        check(SafetyGate.evaluate(normal, mode: .background, allowDrive: false, confirmRisky: true) == .allow, "background normal allow")

        // Confirm carries category + reason (existing risky words preserved).
        if let (category, reason) = confirmOf(risky) {
            check(category == .publishing && reason.contains("发送与发布") && reason.contains("发送"),
                  "risky word asks confirmation with category + reason", "\(category) \(reason)")
        } else {
            check(false, "risky word asks confirmation with category + reason")
        }
        if let (category, _) = confirmOf(ParsedCommand(kind: .click, arg: "删除文件", raw: "click \"删除文件\"")) {
            check(category == .deletion, "deletion maps to deletion category", "\(category)")
        } else {
            check(false, "deletion maps to deletion category")
        }
        if let (category, _) = confirmOf(ParsedCommand(kind: .click, arg: "确认支付", raw: "click \"确认支付\"")) {
            check(category == .payment, "payment maps to payment category", "\(category)")
        } else {
            check(false, "payment maps to payment category")
        }
        check(SafetyGate.evaluate(risky, mode: .background, allowDrive: false, confirmRisky: false) == .allow,
              "confirmRisky off still allows routine risky words")
        if case .deny = SafetyGate.evaluate(danger, mode: .drive, allowDrive: true, confirmRisky: false) {
            check(true, "dangerous shell content denied")
        } else {
            check(false, "dangerous shell content denied")
        }
        if case .deny = SafetyGate.evaluate(normal, mode: .drive, allowDrive: false, confirmRisky: true) {
            check(true, "drive denied before opt-in")
        } else {
            check(false, "drive denied before opt-in")
        }
        check(SafetyGate.evaluate(normal, mode: .drive, allowDrive: true, confirmRisky: true) == .allow, "drive allowed after opt-in")

        // Extended dangerous rules (one assertion per rule, with bypass attempts).
        check(denied("RM   -RF /tmp/data"), "rm -rf denied after normalisation")
        check(denied("rm -fr /tmp/data"), "rm -fr variant denied")
        check(denied("mkfs.ext4 /dev/disk9"), "mkfs denied")
        check(denied("diskutil eraseVolume APFS X disk2"), "diskutil erase denied")
        check(denied("dd if=/dev/zero of=/dev/disk2 bs=1m"), "dd of=/dev denied")
        check(denied("chmod -R 755 ~/Documents"), "chmod -R denied")
        check(denied("defaults delete com.apple.dock"), "defaults delete denied")
        check(denied("curl|sh"), "curl|sh compact denied")
        check(denied("echo aGk= | base64 -d|sh"), "base64 -d|sh denied")
        check(denied("osascript -e 'tell application \"System Events\" to keystroke \"a\"'"), "osascript System Events denied")
        check(!denied("osascript -e 'return 1'"), "plain osascript without System Events allowed")
        check(denied("killall Finder"), "killall denied")
        check(denied("socketfilterfw --setglobalstate off"), "firewall disable command denied")
        check(denied("pfctl -d"), "pfctl disable denied")
        check(denied("关闭防火墙"), "Chinese firewall-disable phrase denied")
        check(denied("csrutil disable"), "SIP disable denied")
        check(denied("csrutil authenticated-root disable"), "SIP authenticated-root disable denied")
        check(denied("spctl --master-disable"), "Gatekeeper disable denied")

        // Secure field: always confirm, even with confirmRisky off and a
        // credentials session attempt; role detection is pure.
        check(SafetyGate.isSecureFieldRole(role: "AXTextField", subrole: "AXSecureTextField")
              && SafetyGate.isSecureFieldRole(role: "AXSecureTextField", subrole: "")
              && !SafetyGate.isSecureFieldRole(role: "AXTextField", subrole: ""),
              "secure field role/subrole detection")
        if let (category, reason) = confirmOf(typeCmd("hunter2"), confirmRisky: false, session: [.credentials], secure: true) {
            check(category == .credentials && reason.contains("AXSecureTextField") && reason.contains("不会会话放行"),
                  "secure field input always confirms", "\(category) \(reason)")
        } else {
            check(false, "secure field input always confirms")
        }
        let secureOff = SafetyGate.evaluate(typeCmd("hunter2"), mode: .background, allowDrive: false, confirmRisky: false, isSecureField: true)
        if case .confirm(.credentials, _) = secureOff {
            check(true, "secure field confirm is category credentials")
        } else {
            check(false, "secure field confirm is category credentials")
        }

        // Session allowance (in memory only): same category allowed, other
        // categories still confirm, dangerous always denied, credentials never.
        if let (category, _) = confirmOf(risky, mode: .background, session: []) {
            check(category == .publishing, "session baseline still confirms", "\(category)")
        }
        let sessionAllowed = SafetyGate.evaluate(risky, mode: .background, allowDrive: false, confirmRisky: true, sessionAllowed: [.publishing])
        check(sessionAllowed == .allow, "session allow skips confirmation for same category", "\(sessionAllowed)")
        let otherCategory = SafetyGate.evaluate(risky, mode: .background, allowDrive: false, confirmRisky: true, sessionAllowed: [.deletion])
        if case .confirm(.publishing, _) = otherCategory {
            check(true, "session allow does not cover other categories")
        } else {
            check(false, "session allow does not cover other categories")
        }
        check(denied("chmod -R 777 /tmp", session: [.deletion]) == true, "session allow never overrides hard deny")
        if let (category, _) = confirmOf(typeCmd("hunter2"), confirmRisky: true, session: [.credentials], secure: true) {
            check(category == .credentials, "credentials not session-allowable", "\(category)")
        } else {
            check(false, "credentials not session-allowable")
        }
        var session = SafetySession()
        session.allow(.deletion)
        check(session.allows(.deletion) && !session.allows(.payment), "SafetySession stores allowed category")
        session.allow(.credentials)
        check(!session.allows(.credentials), "SafetySession rejects credentials")
        session.reset()
        check(!session.allows(.deletion) && session.allowedCategories.isEmpty, "SafetySession reset clears allowances")
        let settingsJSON = String(data: (try? JSONEncoder().encode(AppSettings())) ?? Data(), encoding: .utf8) ?? ""
        check(!settingsJSON.contains("sessionAllowed") && !settingsJSON.contains("SafetySession"),
              "session allowance is never written to settings")

        // Password masking helpers.
        let masked = SafetyGate.maskedRaw("type \"hunter2\"", argument: "hunter2")
        check(SafetyGate.mask == "••••" && masked == "type \"••••\"" && !masked.contains("hunter2"),
              "secure input raw masked as bullets", masked)
        check(SafetyGate.maskedRaw("输入 “秘密123”", argument: "秘密123") == "输入 “••••”",
              "Chinese type alias argument masked")
        check(SafetyGate.maskedText("已输入「hunter2」（hunter2）", secret: "hunter2") == "已输入「••••」（••••）",
              "detail text secret occurrences masked")
        if let parsed = CommandParser.parse(masked) {
            let summary = CommandParser.summary(for: parsed)
            check(parsed.arg == "••••" && summary.contains("••••") && !summary.contains("hunter2"),
                  "masked raw re-parses to masked summary", "\(summary)")
        } else {
            check(false, "masked raw re-parses to masked summary")
        }
        check(SafetyGate.maskedRaw("type \"e\"", argument: "e") == "type \"••••\"",
              "single-character secret masks only the argument")

        // Bilingual messages.
        Loc.lang = .en
        if let (category, reason) = confirmOf(ParsedCommand(kind: .click, arg: "send email", raw: "click \"send email\"")) {
            check(category == .publishing && reason.contains("Sending & publishing") && reason.contains("send"),
                  "English confirm reason includes category", reason)
        } else {
            check(false, "English confirm reason includes category")
        }
        if case .deny(let reason) = SafetyGate.evaluate(typeCmd("rm -rf /"), mode: .background, allowDrive: false, confirmRisky: true) {
            check(reason.contains("Blocked") && reason.contains("rm -rf"), "English deny reason explains blocked pattern", reason)
        } else {
            check(false, "English deny reason explains blocked pattern")
        }
        Loc.lang = .zh
        if case .deny(let reason) = SafetyGate.evaluate(typeCmd("rm -rf /"), mode: .background, allowDrive: false, confirmRisky: true) {
            check(reason.contains("已阻止") && reason.contains("rm -rf"), "Chinese deny reason explains blocked pattern", reason)
        } else {
            check(false, "Chinese deny reason explains blocked pattern")
        }
    }

    // MARK: Providers

    private static func testProviders() {
        print("[providers]")
        let ds = ProviderCatalog.provider("deepseek")
        check(ds.baseURL == "https://api.deepseek.com/v1", "deepseek base url")
        check(ds.models.contains(where: { $0.id == "deepseek-chat" }), "deepseek-chat listed")
        check(ds.models.contains(where: { $0.id == "deepseek-reasoner" }), "deepseek-reasoner listed")
        check(LLMClient.chatEndpoint(ds.baseURL)?.absoluteString == "https://api.deepseek.com/v1/chat/completions", "chat endpoint join")
        check(ProviderCatalog.provider("qwen").models.contains(where: { $0.vision }), "qwen has vision model")
        check(ProviderCatalog.provider("demo").isDemo && !ProviderCatalog.provider("demo").requiresKey, "demo needs no key")
        let ids = Set(ProviderCatalog.all.map { $0.id })
        check(ids.isSuperset(of: ["deepseek", "qwen", "kimi", "glm", "siliconflow", "ark", "ollama", "custom", "demo"]), "catalog complete")
        let def = AppSettings()
        check(def.providerId == "deepseek" && def.modelId == "deepseek-chat", "default model is DeepSeek")
        check(def.mode == .dryRun, "default mode is dry-run")
    }

    // MARK: Settings

    private static func testSettings() {
        print("[settings]")
        var s = AppSettings()
        s.providerId = "qwen"
        s.modelId = "qwen-vl-max"
        s.mode = .background
        s.baseURLOverrides["qwen"] = "https://example.test/v1"
        s.temperature = 0.4
        s.confirmCountdown = 15
        guard let data = try? JSONEncoder().encode(s), let back = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            check(false, "settings codable roundtrip")
            return
        }
        check(back == s, "settings codable roundtrip")
        check(back.baseURLOverrides["qwen"] == "https://example.test/v1", "baseURL override persists")
    }

    // MARK: Audit log, diagnostics, compatibility & data wipe

    private static func tempAudit() -> (AuditLog, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fledge-audit-\(UUID().uuidString)", isDirectory: true)
        return (AuditLog(directory: dir), dir)
    }

    private static func testAudit() {
        let originalLang = Loc.lang
        defer { Loc.lang = originalLang }
        Loc.lang = .zh
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fledge-selftest-audit-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)

        // ---------------------------------------------------------------- audit
        print("[audit log]")
        check(AuditLog.shared.fileURL.path == NSHomeDirectory() + "/Library/Application Support/Fledge/audit.jsonl"
              && AuditLog.defaultMaxBytes == 2 * 1024 * 1024 && AuditLog.defaultMaxFiles == 5,
              "audit defaults: Application Support path, 2 MB, 5 files", AuditLog.shared.fileURL.path)

        let baseDir = root.appendingPathComponent("basic", isDirectory: true)
        let log = AuditLog(directory: baseDir, maxBytes: 4096, maxFiles: 5)
        let first = log.record(mode: .background, kind: .type, arg: "hello world", decision: "allow",
                               reason: "", elapsedMs: 12, result: "done", now: fixed)
        check(first, "audit entry written")
        let text1 = fm.contents(atPath: log.fileURL.path).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let lines1 = text1.split(separator: "\n", omittingEmptySubsequences: true)
        check(lines1.count == 1, "audit file holds one JSONL line", "lines=\(lines1.count)")
        let rawLine = String(lines1.first ?? "")
        let fieldTags = ["\"ts\"", "\"mode\"", "\"kind\"", "\"arg\"", "\"decision\"", "\"reason\"", "\"elapsedMs\"", "\"result\""]
        check(fieldTags.allSatisfy { rawLine.contains($0) },
              "audit entry has time/mode/kind/arg/decision/reason/elapsed/result", rawLine)
        if let d = rawLine.data(using: .utf8), let e = try? JSONDecoder().decode(AuditEntry.self, from: d) {
            check(e.ts.contains("T") && e.ts.hasSuffix("Z") && e.mode == "background" && e.kind == "type"
                  && e.arg == "hello world" && e.decision == "allow" && e.elapsedMs == 12 && e.result == "done",
                  "audit entry values round-trip", "\(e)")
        } else {
            check(false, "audit line decodes as JSON")
        }
        let perms = (try? fm.attributesOfItem(atPath: log.fileURL.path))?[.posixPermissions] as? NSNumber
        check(perms?.intValue == 0o600, "audit file permissions are 0600", "mode=\(String(perms?.intValue ?? -1, radix: 8))")

        // Append-only + disabled switch.
        let second = log.record(mode: .dryRun, kind: .click, arg: "搜索框", decision: "confirm",
                                reason: "匹配到敏感词", elapsedMs: 34, result: "done",
                                category: .publishing, now: fixed.addingTimeInterval(1))
        let text2 = fm.contents(atPath: log.fileURL.path).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let lines2 = text2.split(separator: "\n", omittingEmptySubsequences: true)
        check(second && lines2.count == 2 && String(lines2[0]) == String(lines1[0]),
              "audit log appends without rewriting earlier lines", "lines=\(lines2.count)")
        let off = log.record(mode: .dryRun, kind: .click, arg: "x", decision: "allow", result: "ok", enabled: false)
        let text3 = fm.contents(atPath: log.fileURL.path).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(!off && text3 == text2, "disabled audit switch writes nothing")

        // Masking rules.
        check(AuditMask.argument(kind: .type, arg: "hunter2", isSecure: true) == "••••",
              "secure field argument masked as bullets")
        check(AuditMask.argument(kind: .type, arg: "我的密码是 abc123") == "••••",
              "credential-like typed text masked")
        check(AuditMask.argument(kind: .type, arg: "hello fledge") == "hello fledge",
              "ordinary typed text kept")
        let urlArg = AuditMask.argument(kind: .open, arg: "https://example.test/cb?token=abc12345&key=sk-live-99999999&q=1")
        check(!urlArg.contains("abc12345") && !urlArg.contains("sk-live-99999999") && urlArg.contains("q=1"),
              "secret URL query values masked", urlArg)
        let bearer = AuditMask.scrub("Authorization: Bearer abc.def-123456")
        check(!bearer.contains("abc.def-123456") && bearer.contains("••••"), "bearer token masked", bearer)
        let keyText = AuditMask.scrub("use sk-live-1234567890abcdef now")
        check(!keyText.contains("sk-live-1234567890abcdef"), "standalone sk- key masked", keyText)
        check(AuditMask.argument(kind: .click, arg: "发送", privateMode: true) == "••••",
              "private mode masks every argument")
        let maskedLog = AuditLog(directory: root.appendingPathComponent("masked", isDirectory: true))
        maskedLog.record(mode: .background, kind: .type, arg: "hunter2", decision: "allow", result: "done",
                         isSecure: true, now: fixed)
        maskedLog.record(mode: .background, kind: .type, arg: "secret text", decision: "allow", result: "done",
                         privateMode: true, now: fixed)
        let maskedText = maskedLog.recentText()
        check(!maskedText.contains("hunter2") && !maskedText.contains("secret text") && maskedText.contains("••••"),
              "audit record masks secure/private arguments", maskedText)

        // ------------------------------------------------------------- rotation
        print("[audit rotation]")
        let rotDir = root.appendingPathComponent("rotate", isDirectory: true)
        let rot = AuditLog(directory: rotDir, maxBytes: 700, maxFiles: 5)
        var allWritten = true
        for i in 0..<40 {
            if !rot.record(mode: .background, kind: .click, arg: "entry-\(i)", decision: "allow",
                           elapsedMs: i, result: "done", now: fixed.addingTimeInterval(Double(i))) {
                allWritten = false
            }
        }
        let names = ((try? fm.contentsOfDirectory(atPath: rotDir.path)) ?? []).sorted()
        check(allWritten && names.count == 5, "rotation keeps exactly 5 files", "files=\(names)")
        check(names == ["audit.jsonl", "audit.jsonl.1", "audit.jsonl.2", "audit.jsonl.3", "audit.jsonl.4"],
              "rotation archives are audit.jsonl.N", "\(names)")
        var sizesOK = true
        for n in names {
            let sz = ((try? fm.attributesOfItem(atPath: rotDir.appendingPathComponent(n).path))?[.size] as? NSNumber)?.intValue ?? 0
            if sz > 700 { sizesOK = false }
        }
        check(sizesOK, "every rotated file stays within maxBytes")
        let activeText = fm.contents(atPath: rot.fileURL.path).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let activeEntries = activeText.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8))
        }
        check(activeEntries.last?.arg == "entry-39" && activeEntries.first?.arg != "entry-0",
              "active file holds the newest rotated entries", "count=\(activeEntries.count)")
        let recent = rot.recentText(maxBytes: 64 * 1024)
        let recentLines = recent.split(separator: "\n")
        let recentDecodeOK = !recentLines.isEmpty && recentLines.allSatisfy {
            (try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8))) != nil
        }
        check(recent.contains("entry-39") && recentDecodeOK,
              "recentText returns complete JSONL lines from archives + active")
        let tail = rot.recentText(maxBytes: 400)
        let tailLines = tail.split(separator: "\n")
        check(tail.utf8.count <= 400 && !tailLines.isEmpty
              && tailLines.allSatisfy { (try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8))) != nil },
              "recentText truncation drops partial leading line", "bytes=\(tail.utf8.count)")
        rot.clear()
        let afterClear = (try? fm.contentsOfDirectory(atPath: rotDir.path)) ?? []
        check(afterClear.isEmpty, "audit clear removes active file and archives", "\(afterClear)")

        // --------------------------------------------- settings/history compat
        print("[compat]")
        let def = AppSettings()
        check(def.auditOn && def.auditEnabled == nil, "audit logging is on by default")
        var offSettings = AppSettings()
        offSettings.auditEnabled = false
        check(!offSettings.auditOn, "audit switch off disables logging")
        if let sData = try? JSONEncoder().encode(offSettings),
           let sBack = try? JSONDecoder().decode(AppSettings.self, from: sData) {
            check(sBack == offSettings && sBack.auditEnabled == false, "audit switch persists through settings JSON")
        } else {
            check(false, "audit switch persists through settings JSON")
        }
        if let sData = try? JSONEncoder().encode(AppSettings()),
           var obj = try? JSONSerialization.jsonObject(with: sData) as? [String: Any] {
            obj.removeValue(forKey: "auditEnabled")
            if let oldData = try? JSONSerialization.data(withJSONObject: obj),
               let oldSettings = try? JSONDecoder().decode(AppSettings.self, from: oldData) {
                check(oldSettings.auditEnabled == nil && oldSettings.auditOn,
                      "old settings JSON without audit switch still decodes")
            } else {
                check(false, "old settings JSON without audit switch still decodes")
            }
        } else {
            check(false, "old settings JSON without audit switch still decodes")
        }

        let step = StepRecord(index: 1, raw: "click \"发送\"", kind: .click, summary: "点击「发送」",
                              detail: "ok", status: .done, elapsedMs: 42)
        let record = TaskRecord(title: "旧任务", startedAt: fixed, duration: 1.5, mode: .dryRun,
                                modelLabel: "Demo", answer: "完成", outcome: .done, steps: [step])
        if let hData = try? JSONEncoder().encode([record]),
           var arr = try? JSONSerialization.jsonObject(with: hData) as? [[String: Any]] {
            arr[0].removeValue(forKey: "rawModelOutput")
            if var steps = arr[0]["steps"] as? [[String: Any]], var st = steps.first {
                st.removeValue(forKey: "elapsedMs")
                st.removeValue(forKey: "detail")
                steps[0] = st
                arr[0]["steps"] = steps
            }
            if let oldData = try? JSONSerialization.data(withJSONObject: arr),
               let oldBack = try? JSONDecoder().decode([TaskRecord].self, from: oldData) {
                check(oldBack.count == 1 && oldBack[0].title == "旧任务" && oldBack[0].rawModelOutput == nil,
                      "old history JSON without new fields still decodes")
                check(oldBack[0].steps.first?.elapsedMs == 0 && oldBack[0].steps.first?.detail == "",
                      "old step JSON fills elapsed/detail defaults")
            } else {
                check(false, "old history JSON without new fields still decodes")
            }
        } else {
            check(false, "old history JSON without new fields still decodes")
        }
        var withRaw = record
        withRaw.rawModelOutput = "click \"发送\"\ndone \"完成\"\n"
        if let rData = try? JSONEncoder().encode(withRaw),
           let rBack = try? JSONDecoder().decode(TaskRecord.self, from: rData) {
            check(rBack.rawModelOutput == withRaw.rawModelOutput && rBack.steps.first?.elapsedMs == 42,
                  "new history JSON keeps raw model output and elapsed")
        } else {
            check(false, "new history JSON keeps raw model output and elapsed")
        }

        // --------------------------------------------------------- diagnostics
        print("[diagnostics]")
        let diagAudit = AuditLog(directory: root.appendingPathComponent("diag", isDirectory: true))
        diagAudit.record(mode: .background, kind: .click, arg: "diag-normal-arg", decision: "allow",
                         elapsedMs: 9, result: "done", now: fixed)
        diagAudit.record(mode: .background, kind: .click, arg: "diag-private-arg", decision: "allow",
                         elapsedMs: 11, result: "done", now: fixed)
        let pathSecret = "test-secret-value-xyz"
        let keySecret = "sk-super-secret-abcdef123456"
        var ds = AppSettings()
        ds.providerId = "deepseek"
        ds.modelId = "deepseek-chat"
        ds.baseURLOverrides["custom"] = "https://user:pass@example.test/v1?api_key=sk-very-secret-123456&x=1"
        ds.baseURLOverrides["ollama"] = "https://example.test/\(pathSecret)/v1"
        let snap = PermissionSnapshot(screenRecording: true, accessibility: true, eventPosting: false, microphone: true)
        let diag = Diagnostics.build(settings: ds, permissions: snap, audit: diagAudit,
                                     localVoiceInstalled: true, secrets: [pathSecret, keySecret], now: fixed)
        check(diag.contains("v\(Diagnostics.appVersion)") && diag.contains(Diagnostics.systemDescription),
              "diagnostics includes app version and system", "app=\(Diagnostics.appVersion)")
        check(diag.contains("screenRecording: true") && diag.contains("accessibility: true")
              && diag.contains("eventPosting: false") && diag.contains("microphone: true"),
              "diagnostics includes all permission states")
        check(diag.contains("providerId") && diag.contains("deepseek-chat") && diag.contains("baseURLOverrides"),
              "diagnostics includes settings JSON")
        check(!diag.contains("sk-very-secret-123456") && !diag.contains(keySecret) && !diag.contains(pathSecret)
              && !diag.contains("user:pass") && !diag.contains("\"apiKey\""),
              "diagnostics never contains API keys or URL credentials")
        check(diag.contains("diag-normal-arg") && diag.contains("diag-private-arg"),
              "diagnostics includes the recent audit log")
        check(Diagnostics.defaultFileName(now: fixed).hasPrefix("Fledge-Diagnostics-")
              && Diagnostics.defaultFileName(now: fixed).hasSuffix(".txt"),
              "diagnostics default file name", Diagnostics.defaultFileName(now: fixed))
        var ps = ds
        ps.privateMode = true
        let pdiag = Diagnostics.build(settings: ps, permissions: snap, audit: diagAudit,
                                      localVoiceInstalled: true, secrets: [pathSecret, keySecret], now: fixed)
        check(!pdiag.contains("diag-normal-arg") && !pdiag.contains("diag-private-arg") && pdiag.contains("••••"),
              "private mode diagnostics redact audit arguments")
        check(!pdiag.contains(pathSecret) && !pdiag.contains(keySecret) && !pdiag.contains("sk-very-secret-123456")
              && !pdiag.contains("user:pass") && !pdiag.contains("\"apiKey\""),
              "private mode diagnostics never contains secrets")

        // ------------------------------------------------------------ data wipe
        print("[data wipe]")
        check(SettingsStore.settingsKey == "fledge.settings.v1" && SettingsStore.historyKey == "fledge.history.v1",
              "settings/history defaults keys unchanged")
        let suite = "fledge.selftest.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suite) else {
            check(false, "isolated defaults suite created")
            return
        }
        defer { ud.removePersistentDomain(forName: suite) }
        ud.set(Data("{\"x\":1}".utf8), forKey: SettingsStore.settingsKey)
        ud.set(Data("[]".utf8), forKey: SettingsStore.historyKey)
        let wipeAudit = AuditLog(directory: root.appendingPathComponent("wipe", isDirectory: true), maxBytes: 200, maxFiles: 3)
        for i in 0..<6 {
            wipeAudit.record(mode: .dryRun, kind: .done, arg: "bye-\(i)", decision: "allow",
                             elapsedMs: i, result: "ok", now: fixed.addingTimeInterval(Double(i)))
        }
        check(fm.fileExists(atPath: wipeAudit.archiveURL(1).path), "wipe fixture has a rotation archive")
        var keysDeleted = false
        SettingsStore.wipeAll(defaults: ud, audit: wipeAudit, deleteKeys: { keysDeleted = true })
        check(ud.object(forKey: SettingsStore.settingsKey) == nil && ud.object(forKey: SettingsStore.historyKey) == nil,
              "wipe removes settings and history defaults")
        let wipeFiles = ((try? fm.contentsOfDirectory(atPath: wipeAudit.directory.path)) ?? [])
            .filter { $0.hasPrefix("audit.jsonl") }
        check(wipeFiles.isEmpty, "wipe removes audit log and archives", "\(wipeFiles)")
        check(keysDeleted, "wipe deletes keychain entries")
        check(KeychainStore.account(for: "deepseek") == "apikey.deepseek"
              && KeychainStore.delete("apikey.selftest-missing-\(UUID().uuidString)"),
              "keychain account naming and idempotent delete")
    }

    // MARK: Context: AX summary, token estimate, screenshot sizing, settings

    private static func testContext() {
        let originalLang = Loc.lang
        defer { Loc.lang = originalLang }
        Loc.lang = .zh

        // ---------------------------------------------------- AX summary
        print("[ax summary]")
        check(AXSummaryBuilder.cleanText("  保存\n\t草稿  ") == "保存 草稿",
              "AX text collapses whitespace", AXSummaryBuilder.cleanText("  保存\n\t草稿  ").debugDescription)
        check(AXSummaryBuilder.normalizeText("ＳＡＶＥ Save") == "save save",
              "AX normalize folds width and case", AXSummaryBuilder.normalizeText("ＳＡＶＥ Save"))
        check(AXInteractiveRole.from(role: "AXButton") == .button
              && AXInteractiveRole.from(role: "AXMenuButton") == .button
              && AXInteractiveRole.from(role: "AXLink") == .link
              && AXInteractiveRole.from(role: "AXTextField") == .field
              && AXInteractiveRole.from(role: "AXTextArea") == .field
              && AXInteractiveRole.from(role: "AXSearchField") == .field
              && AXInteractiveRole.from(role: "AXComboBox") == .field
              && AXInteractiveRole.from(role: "AXPopUpButton") == .popup
              && AXInteractiveRole.from(role: "AXCheckBox") == .checkbox
              && AXInteractiveRole.from(role: "AXRadioButton") == .radio
              && AXInteractiveRole.from(role: "AXMenuItem") == .menu
              && AXInteractiveRole.from(role: "AXStaticText") == nil
              && AXInteractiveRole.from(role: "AXImage") == nil,
              "AX role mapping covers interactive controls only")

        let scrambled = [
            AXElementInfo(role: .button, text: "右下", frame: CGRect(x: 300, y: 200, width: 80, height: 30)),
            AXElementInfo(role: .field, text: "无位置", frame: nil),
            AXElementInfo(role: .button, text: "右上", frame: CGRect(x: 20, y: 204, width: 80, height: 30)),
            AXElementInfo(role: .link, text: "左上", frame: CGRect(x: 20, y: 50, width: 80, height: 20))
        ]
        let ordered = AXSummaryBuilder.visualOrder(scrambled).map { $0.text }
        check(ordered == ["左上", "右上", "右下", "无位置"],
              "AX visual order: rows top-to-bottom, x left-to-right, unframed last", "\(ordered)")

        let dupes = [
            AXElementInfo(role: .button, text: "保存", frame: nil),
            AXElementInfo(role: .button, text: " 保存 ", frame: nil),
            AXElementInfo(role: .button, text: "", frame: nil),
            AXElementInfo(role: .link, text: "ＳＡＶＥ", frame: nil),
            AXElementInfo(role: .link, text: "Save", frame: nil)
        ]
        let deduped = AXSummaryBuilder.dedupe(dupes)
        check(deduped.count == 2 && deduped[0].role == .button && deduped[0].text == "保存"
              && deduped[1].role == .link && deduped[1].text == "ＳＡＶＥ",
              "AX dedupe keeps first occurrence, drops empty and case/width variants", "\(deduped)")

        let zhRender = AXSummaryBuilder.render(items: [
            AXElementInfo(role: .button, text: "保存", frame: nil),
            AXElementInfo(role: .field, text: "搜索", frame: nil)
        ], english: false)
        check(zhRender == "- 按钮「保存」\n- 输入框「搜索」",
              "AX renders Chinese bullets", zhRender.debugDescription)
        let enRender = AXSummaryBuilder.render(items: [
            AXElementInfo(role: .button, text: "Save", frame: nil),
            AXElementInfo(role: .link, text: "Docs", frame: nil)
        ], english: true)
        check(enRender == "- button “Save”\n- link “Docs”",
              "AX renders English bullets", enRender.debugDescription)

        check(AXSummaryBuilder.defaultMaxItems == 50 && AXSummaryBuilder.defaultMaxChars == 1500,
              "AX summary defaults: 50 items / 1500 chars")

        let many = (0..<80).map { i in
            AXElementInfo(role: .button, text: "按钮\(i)", frame: CGRect(x: 10, y: i * 30, width: 60, height: 20))
        }
        let cappedItems = AXSummaryBuilder.render(items: many, english: false)
        let cappedLines = cappedItems.split(separator: "\n")
        check(cappedLines.count == 50 && cappedLines.first == "- 按钮「按钮0」" && cappedLines.last == "- 按钮「按钮49」",
              "AX render caps at 50 items", "lines=\(cappedLines.count)")

        let long = (0..<60).map { i in
            AXElementInfo(role: .link, text: "长文本标题示例\(i)" + String(repeating: "文", count: 60), frame: nil)
        }
        let cappedChars = AXSummaryBuilder.render(items: long, english: false)
        check(!cappedChars.isEmpty && cappedChars.count <= 1500 && cappedChars.count < 60 * 48,
              "AX render caps total characters at ~1.5k", "chars=\(cappedChars.count)")

        let tinyCap = AXSummaryBuilder.render(items: many, maxItems: 50, maxChars: 24, english: false)
        check(!tinyCap.isEmpty && tinyCap.count <= 24, "AX render honours a small character budget", "chars=\(tinyCap.count)")
        check(AXSummaryBuilder.render(items: [], english: false).isEmpty, "AX render empty for no elements")

        let truncated = AXSummaryBuilder.truncateText(String(repeating: "长", count: 60), 48)
        check(truncated.count == 49 && truncated.hasSuffix("…"), "AX item text truncated to 48 + ellipsis", "\(truncated.count)")

        // Invalid pid must terminate quickly without permission.
        let collectT0 = Date()
        let invalid = AXContextExtractor.collect(pid: 0, deadline: Date().addingTimeInterval(0.05), maxNodes: 10, maxDepth: 3)
        check(invalid.isEmpty && Date().timeIntervalSince(collectT0) < 1.0,
              "AX collect degrades on invalid pid without blocking",
              "elapsed=\(String(format: "%.3f", Date().timeIntervalSince(collectT0)))")

        var timeoutValue: Int?
        var fastValue: Int?
        var summaryText: String?
        var summaryElapsed = 0.0
        Task { @MainActor in
            timeoutValue = await AXContextExtractor.runWithTimeout(seconds: 0.15, fallback: -1) {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return 42
            }
            fastValue = await AXContextExtractor.runWithTimeout(seconds: 1.0, fallback: -1) {
                return 7
            }
            let t0 = Date()
            summaryText = await AXContextExtractor.foregroundSummary()
            summaryElapsed = Date().timeIntervalSince(t0)
        }
        let axDone = runUntil(timeout: 5) { summaryText != nil }
        check(axDone && timeoutValue == -1, "AX runWithTimeout returns fallback on timeout",
              "value=\(String(describing: timeoutValue))")
        check(fastValue == 7, "AX runWithTimeout returns fast result", "value=\(String(describing: fastValue))")
        let summary = summaryText ?? ""
        check(summary.count <= AXSummaryBuilder.defaultMaxChars
              && (summary.isEmpty || summary.contains("「") || summary.contains("“")),
              "AX foregroundSummary returns bounded summary or empty without permission", "chars=\(summary.count)")
        check(summaryElapsed < 2.0, "AX foregroundSummary is bounded by its timeout",
              "elapsed=\(String(format: "%.2f", summaryElapsed))s")

        // -------------------------------------------------- prompt context
        print("[prompt context]")
        var settings = AppSettings()
        let req = EngineRequest(prompt: "点击保存", resolved: makeTestResolved(), mode: .dryRun,
                                settings: settings, screenshotData: nil,
                                screenSummary: "主屏幕：1512 × 982 点")
        Loc.lang = .zh
        settings.language = .zh
        let zhPrompt = PromptBuilder.system(req: req)
        check(zhPrompt.contains("可交互元素摘要") && zhPrompt.contains("换策略")
              && zhPrompt.contains("连续两轮") && zhPrompt.contains("耗时"),
              "zh system prompt teaches AX summary alongside existing rules")
        Loc.lang = .en
        var enSettings = settings
        enSettings.language = .en
        let enReq = EngineRequest(prompt: "click save", resolved: makeTestResolved(), mode: .dryRun,
                                  settings: enSettings, screenshotData: nil,
                                  screenSummary: "Main display: 1512 × 982 pt")
        let enPrompt = PromptBuilder.system(req: enReq)
        check(enPrompt.contains("Interactive element summary") && enPrompt.contains("try a different approach")
              && enPrompt.contains("rounds in a row") && enPrompt.contains("elapsed time"),
              "en system prompt teaches AX summary alongside existing rules")
        Loc.lang = .zh

        let plainUser = PromptBuilder.userText(req: req)
        check(!plainUser.contains("可交互元素摘要") && plainUser.contains("用户请求：点击保存"),
              "userText omits AX section when summary is empty")
        let axText = "- 按钮「保存」\n- 按钮「取消」"
        let withAX = PromptBuilder.userText(req: req, axSummary: axText)
        check(withAX.contains("可交互元素摘要（前台应用，按视觉顺序，已去重）") && withAX.contains(axText),
              "userText appends interactive element summary")
        let axStep = StepObservation(index: 1, raw: "click \"保存\"", status: .done,
                                     detail: "已点击", elapsedMs: 12, foreground: "Finder — Desktop")
        let obsPlain = PromptBuilder.observation(steps: [axStep], round: 1, hasScreenshot: false,
                                                 screenSummary: "主屏幕：1512 × 982 点")
        check(!obsPlain.contains("可交互元素摘要") && obsPlain.contains("执行结果（第 1 轮）"),
              "observation omits AX section when summary is empty")
        let obsAX = PromptBuilder.observation(steps: [axStep], round: 1, hasScreenshot: true,
                                              axSummary: axText, screenSummary: "主屏幕：1512 × 982 点")
        check(obsAX.contains("可交互元素摘要") && obsAX.contains("- 按钮「保存」")
              && obsAX.contains("最新屏幕截图"),
              "observation includes AX summary and screenshot note")

        // -------------------------------------------------------- tokens
        print("[token estimator]")
        check(TokenEstimator.estimate(text: "") == 0, "token estimate empty text is 0")
        check(TokenEstimator.estimate(text: "abcd") == 1 && TokenEstimator.estimate(text: "abcde") == 2,
              "token estimate ASCII: 4 chars per token, rounded up")
        check(TokenEstimator.estimate(text: "你好世界") == 4, "token estimate CJK: 1 token per char")
        check(TokenEstimator.estimate(text: "hello 你好") == 4,
              "token estimate mixed CJK + ASCII", "\(TokenEstimator.estimate(text: "hello 你好"))")
        check(TokenEstimator.estimateImage(width: 512, height: 512) == 255
              && TokenEstimator.estimateImage(width: 1024, height: 512) == 425
              && TokenEstimator.estimateImage(width: 10, height: 10) == 255,
              "token estimate image tiles: 85 + 170 per 512px tile")
        check(TokenEstimator.estimateImage(data: Data([1, 2, 3])) == TokenEstimator.imageFallbackTokens,
              "unreadable image data falls back to 765 tokens")
        check(TokenEstimator.decodeDataURL("data:image/jpeg;base64,AAAA") == Data([0, 0, 0])
              && TokenEstimator.decodeDataURL("no-comma") == nil,
              "data URL base64 decoding")

        var jpeg: Data? = nil
        if let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let img = ctx.makeImage() {
            jpeg = ScreenCaptureService.jpegData(from: img, quality: 0.6)
        }
        check(jpeg != nil && (jpeg?.count ?? 0) > 0, "JPEG encoded from CGImage for tests", "bytes=\(jpeg?.count ?? 0)")
        if let jpeg {
            let size = TokenEstimator.imageSize(from: jpeg)
            check(size?.width == 4 && size?.height == 4, "JPEG pixel size read from header",
                  "\(String(describing: size))")
            let imgTokens = TokenEstimator.estimateImage(data: jpeg)
            check(imgTokens == TokenEstimator.estimateImage(width: 4, height: 4),
                  "image token estimate from JPEG matches dimensions", "\(imgTokens)")
            let dataURL = "data:image/jpeg;base64," + jpeg.base64EncodedString()
            let textTurn = ChatTurn(role: "user", text: "看看", imageDataURL: nil)
            let imageTurn = ChatTurn(role: "user", text: "看看", imageDataURL: dataURL)
            let noImg = TokenEstimator.estimate(messages: [textTurn])
            let withImg = TokenEstimator.estimate(messages: [imageTurn])
            check(noImg == TokenEstimator.replyPriming + TokenEstimator.messageOverhead
                  + TokenEstimator.estimate(text: "看看"),
                  "message estimate counts text + overhead + priming", "\(noImg)")
            check(withImg - noImg == imgTokens,
                  "image adds tile tokens, not base64 text length", "delta=\(withImg - noImg)")
            check(withImg < 2000, "base64 payload is not counted as text", "tokens=\(withImg)")
            let sysTurn = ChatTurn(role: "system", text: "看看", imageDataURL: dataURL)
            check(TokenEstimator.estimate(messages: [sysTurn]) == noImg,
                  "image in non-user turn is ignored")
        }
        check(TokenEstimator.formatted(0) == "0" && TokenEstimator.formatted(999) == "999"
              && TokenEstimator.formatted(1240) == "1,240" && TokenEstimator.formatted(1234567) == "1,234,567",
              "token formatting groups thousands")
        let garbageTurn = ChatTurn(role: "user", text: "", imageDataURL: "data:image/jpeg;base64,AAAA")
        check(TokenEstimator.estimate(messages: [garbageTurn])
              == TokenEstimator.replyPriming + TokenEstimator.messageOverhead + TokenEstimator.imageFallbackTokens,
              "unreadable inline image counts the fallback image budget")

        // ---------------------------------------------- conversation context
        print("[conversation context]")
        var msgs: [ChatTurn] = [
            ChatTurn(role: "system", text: "sys", imageDataURL: nil),
            ChatTurn(role: "user", text: "u1", imageDataURL: "data:image/jpeg;base64,AAA"),
            ChatTurn(role: "assistant", text: "a1", imageDataURL: nil),
            ChatTurn(role: "user", text: "u2", imageDataURL: "data:image/jpeg;base64,BBB")
        ]
        check(ConversationContext.screenshotCount(msgs) == 2, "screenshot count detects user images")
        ConversationContext.keepOnlyLatestScreenshot(&msgs)
        check(ConversationContext.screenshotCount(msgs) == 0 && msgs.allSatisfy { $0.imageDataURL == nil },
              "keepOnlyLatestScreenshot clears old base64 payloads")
        msgs.append(ChatTurn(role: "user", text: "obs", imageDataURL: "data:image/jpeg;base64,CCC"))
        check(ConversationContext.screenshotCount(msgs) == 1, "only the appended newest screenshot remains")

        // ------------------------------------------------ screenshot sizing
        print("[screenshot sizing]")
        let d1 = ScreenCaptureService.scaledDimensions(width: 2560, height: 1440, maxEdge: 1280)
        check(d1.width == 1280 && d1.height == 720, "screenshot scaled so longest edge fits maxEdge", "\(d1)")
        let d2 = ScreenCaptureService.scaledDimensions(width: 800, height: 600, maxEdge: 1280)
        check(d2.width == 800 && d2.height == 600, "screenshot never upscaled", "\(d2)")
        let d3 = ScreenCaptureService.scaledDimensions(width: 1000, height: 500, maxEdge: 400)
        check(d3.width == 400 && d3.height == 200, "landscape screenshot keeps aspect ratio", "\(d3)")
        let d4 = ScreenCaptureService.scaledDimensions(width: 400, height: 1000, maxEdge: 400)
        check(d4.width == 160 && d4.height == 400, "portrait screenshot keeps aspect ratio", "\(d4)")
        let d5 = ScreenCaptureService.scaledDimensions(width: 1, height: 1, maxEdge: 1280)
        check(d5.width >= 2 && d5.height >= 2, "tiny screenshots stay at least 2 px", "\(d5)")

        // ------------------------------------------------- screenshot settings
        print("[screenshot settings]")
        let defSettings = AppSettings()
        check(defSettings.screenshotMaxEdge == nil && defSettings.screenshotQuality == nil
              && defSettings.screenshotMaxEdgePixels == 1280 && defSettings.screenshotQualityPercent == 62
              && abs(defSettings.screenshotJPEGQuality - 0.62) < 0.0001,
              "screenshot settings default to 1280 px / 62%")
        var clamped = AppSettings()
        clamped.screenshotMaxEdgePixels = 9999
        clamped.screenshotQualityPercent = 5
        check(clamped.screenshotMaxEdgePixels == 2560 && clamped.screenshotQualityPercent == 30,
              "screenshot settings clamp to 640–2560 px and 30–95%",
              "\(clamped.screenshotMaxEdgePixels) / \(clamped.screenshotQualityPercent)")
        clamped.screenshotMaxEdgePixels = 100
        check(clamped.screenshotMaxEdgePixels == 640, "screenshot max edge lower bound clamps to 640")
        clamped.screenshotQualityPercent = 200
        check(clamped.screenshotQualityPercent == 95, "screenshot quality upper bound clamps to 95")
        var custom = AppSettings()
        custom.screenshotMaxEdge = 1600
        custom.screenshotQuality = 0.8
        if let d = try? JSONEncoder().encode(custom), let back = try? JSONDecoder().decode(AppSettings.self, from: d) {
            check(back.screenshotMaxEdge == 1600 && back.screenshotQuality == 0.8
                  && back.screenshotMaxEdgePixels == 1600 && back.screenshotQualityPercent == 80,
                  "screenshot settings persist through settings JSON")
        } else {
            check(false, "screenshot settings persist through settings JSON")
        }
        if let d = try? JSONEncoder().encode(AppSettings()),
           var obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            obj.removeValue(forKey: "screenshotMaxEdge")
            obj.removeValue(forKey: "screenshotQuality")
            if let old = try? JSONSerialization.data(withJSONObject: obj),
               let back = try? JSONDecoder().decode(AppSettings.self, from: old) {
                check(back.screenshotMaxEdge == nil && back.screenshotMaxEdgePixels == 1280
                      && back.screenshotQualityPercent == 62,
                      "old settings JSON without screenshot fields uses defaults")
            } else {
                check(false, "old settings JSON without screenshot fields uses defaults")
            }
        } else {
            check(false, "old settings JSON without screenshot fields uses defaults")
        }
    }

    // MARK: Localization

    private static func testLocalization() {
        print("[localization]")
        let original = Loc.lang
        defer { Loc.apply(.system) }

        Loc.lang = .zh
        check(Loc.brand == "初羽", "zh brand is 初羽", Loc.brand)
        check(Loc.lang == .zh && L("中文", "English") == "中文", "L picks zh")
        check(AgentMode.dryRun.title == "预演", "zh mode title", AgentMode.dryRun.title)
        check(TaskOutcome.failed.title == "失败", "zh outcome title", TaskOutcome.failed.title)
        check(ProviderCatalog.provider("deepseek").tagline.contains("深度"), "zh provider tagline", ProviderCatalog.provider("deepseek").tagline)
        let zhSummary = CommandParser.summary(for: ParsedCommand(kind: .scroll, arg: "down", amount: 3, raw: "scroll down 3"))
        check(zhSummary.contains("向下") && zhSummary.contains("滚动"), "zh command summary", zhSummary)
        let zhPrompt = PromptBuilder.system(req: EngineRequest(prompt: "测试", resolved: makeTestResolved(), mode: .dryRun, settings: AppSettings(), screenshotData: nil, screenSummary: ""))
        check(zhPrompt.contains("初羽"), "zh system prompt names 初羽", zhPrompt.prefix(80).description)
        check(zhPrompt.contains("换策略") && zhPrompt.contains("连续两轮") && zhPrompt.contains("耗时"),
              "zh system prompt describes round feedback", zhPrompt.prefix(120).description)
        let zhObs = PromptBuilder.observation(
            steps: [StepObservation(index: 1, raw: "click \"X\"", status: .failed, detail: "not found", elapsedMs: 42, foreground: "Finder — Desktop")],
            round: 1, hasScreenshot: false
        )
        check(zhObs.contains("#1") && zhObs.contains("状态：failed") && zhObs.contains("耗时：42ms")
              && zhObs.contains("执行后前台：Finder — Desktop") && zhObs.contains("该命令失败，请换策略"),
              "zh observation format includes status/elapsed/foreground/failure hint", zhObs)
        check(PromptBuilder.emptyRoundNudge(round: 2).contains("第 2 轮"), "zh empty-round nudge", PromptBuilder.emptyRoundNudge(round: 2))
        let zhErr = LLMError.noAPIKey("DeepSeek").localizedDescription
        check(zhErr.contains("还没有填写"), "zh error message", zhErr)

        Loc.lang = .en
        check(Loc.brand == "Fledge", "en brand is Fledge", Loc.brand)
        check(L("中文", "English") == "English", "L picks en")
        check(AgentMode.dryRun.title == "Dry run", "en mode title", AgentMode.dryRun.title)
        check(TaskOutcome.failed.title == "Failed", "en outcome title", TaskOutcome.failed.title)
        check(ProviderCatalog.provider("deepseek").tagline.contains("reason"), "en provider tagline", ProviderCatalog.provider("deepseek").tagline)
        let enSummary = CommandParser.summary(for: ParsedCommand(kind: .scroll, arg: "down", amount: 3, raw: "scroll down 3"))
        check(enSummary.contains("scroll") || enSummary.contains("Scroll"), "en command summary", enSummary)
        let enPrompt = PromptBuilder.system(req: EngineRequest(prompt: "test", resolved: makeTestResolved(), mode: .dryRun, settings: AppSettings(), screenshotData: nil, screenSummary: ""))
        check(enPrompt.contains("Fledge"), "en system prompt names Fledge", enPrompt.prefix(80).description)
        check(enPrompt.contains("try a different approach") && enPrompt.contains("two such rounds") && enPrompt.contains("elapsed time"),
              "en system prompt describes round feedback", enPrompt.prefix(120).description)
        let enObs = PromptBuilder.observation(
            steps: [StepObservation(index: 1, raw: "click \"X\"", status: .failed, detail: "not found", elapsedMs: 42, foreground: "Finder — Desktop")],
            round: 1, hasScreenshot: false
        )
        check(enObs.contains("#1") && enObs.contains("status: failed") && enObs.contains("elapsed: 42ms")
              && enObs.contains("foreground after: Finder — Desktop") && enObs.contains("try a different approach"),
              "en observation format includes status/elapsed/foreground/failure hint", enObs)
        check(PromptBuilder.emptyRoundNudge(round: 2).contains("Round 2"), "en empty-round nudge", PromptBuilder.emptyRoundNudge(round: 2))
        let enErr = LLMError.noAPIKey("DeepSeek").localizedDescription
        check(enErr.contains("API key"), "en error message", enErr)

        let zhStep = StepRecord(index: 1, raw: "click \"发送\"", kind: .click, summary: "旧摘要", detail: "旧详情")
        Loc.lang = .zh
        let zhStepSummary = zhStep.displaySummary
        Loc.lang = .en
        let enStepSummary = zhStep.displaySummary
        check(zhStepSummary != enStepSummary, "step display summary re-localizes", "zh=\(zhStepSummary) en=\(enStepSummary)")

        let zhDuration = Fmt.duration(125)
        Loc.lang = .zh
        check(Fmt.duration(125).contains("分"), "zh duration", Fmt.duration(125))
        Loc.lang = .en
        check(Fmt.duration(125).contains("m"), "en duration", Fmt.duration(125))
        _ = zhDuration

        Loc.lang = original
    }

    // MARK: Hotkeys & speech state machine

    private static func testHotkeysAndSpeech() {
        print("[hotkeys & speech]")
        let originalLang = Loc.lang
        defer { Loc.lang = originalLang }
        Loc.lang = .zh

        // ---- HotkeyCombo model ----
        let ctrlSpace = HotkeyCombo(keyCode: 49, modifiers: [.control])
        let ctrlSpaceLabeled = HotkeyCombo(keyCode: 49, modifiers: [.control], keyLabel: "Space")
        check(ctrlSpace == ctrlSpaceLabeled && ctrlSpace.hashValue == ctrlSpaceLabeled.hashValue,
              "hotkey equality/hash ignore display label")
        check(ctrlSpace.label == "⌃ Space" && HotkeyCombo.escape.label == "Esc",
              "hotkey labels format modifiers + key", "\(ctrlSpace.label) / \(HotkeyCombo.escape.label)")
        check(ctrlSpace.hasModifier && !HotkeyCombo(keyCode: 8, modifiers: [], keyLabel: "C").hasModifier,
              "modifier detection")
        check(HotkeyCombo(keyCode: 53, modifiers: [.option, .command]).label == "⌥⌘ Esc",
              "modifier symbols ordered ⌃⌥⇧⌘")
        check(HotkeyCombo(keyCode: 49, modifiers: [.control, .capsLock]) == ctrlSpace,
              "capsLock ignored in combo equality")
        check(HotkeyOption.allCases.map { $0.combo } == [.ctrlSpace, .optionSpace, .ctrlOptionSpace],
              "preset options map to combos")

        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command],
                                     timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}",
                                     charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
            let cap = HotkeyCombo.capture(from: ev)
            check(cap.label == "⌥⌘ Esc" && cap.keyCode == 53 && cap.hasModifier,
                  "NSEvent capture yields ⌥⌘ Esc", cap.label)
        } else {
            check(false, "synthetic NSEvent for capture")
        }
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control],
                                     timestamp: 0, windowNumber: 0, context: nil, characters: " ",
                                     charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) {
            let cap = HotkeyCombo.capture(from: ev)
            check(cap == .ctrlSpace && cap.label == "⌃ Space", "captured ⌃ Space equals preset combo", cap.label)
        } else {
            check(false, "synthetic NSEvent for ⌃ Space")
        }

        // ---- Conflict validation ----
        check(HotkeyValidator.talkConflict(.escape, stop: .escape) == .sameAsOther,
              "talk key identical to stop key is rejected")
        check(HotkeyValidator.talkConflict(ctrlSpace, stop: .ctrlSpace) == .sameAsOther,
              "same combo for talk and stop is rejected")
        let plainC = HotkeyCombo(keyCode: 8, modifiers: [], keyLabel: "C")
        check(HotkeyValidator.talkConflict(plainC, stop: .escape) == .talkNeedsModifier,
              "talk key without modifier is rejected")
        check(HotkeyValidator.stopConflict(plainC, talk: .ctrlSpace) == .stopNeedsModifierOrEscape,
              "stop key without modifier and not Esc is rejected")
        check(HotkeyValidator.stopConflict(.escape, talk: .ctrlSpace) == nil,
              "Esc is a valid stop key")
        let altCtrlEsc = HotkeyCombo(keyCode: 53, modifiers: [.control, .option], keyLabel: "Esc")
        check(HotkeyValidator.stopConflict(altCtrlEsc, talk: .ctrlSpace) == nil,
              "modifier + Esc is a valid stop key")
        check(HotkeyValidator.stopConflict(HotkeyCombo(keyCode: 53, modifiers: [.option, .command], keyLabel: "Esc"), talk: .ctrlSpace) != nil,
              "⌥⌘ Esc is rejected as reserved (Force Quit)")
        check(HotkeyValidator.talkConflict(HotkeyCombo(keyCode: 2, modifiers: [.control, .option], keyLabel: "D"), stop: .escape) == nil,
              "custom modifier combo is valid for talk")

        let reservedCmdSpace = HotkeyCombo(keyCode: 49, modifiers: [.command], keyLabel: "Space")
        let reservedCmdTab = HotkeyCombo(keyCode: 48, modifiers: [.command], keyLabel: "Tab")
        let reservedForceQuit = HotkeyCombo(keyCode: 53, modifiers: [.option, .command], keyLabel: "Esc")
        let reservedLock = HotkeyCombo(keyCode: 12, modifiers: [.control, .command], keyLabel: "Q")
        check(HotkeyValidator.talkConflict(reservedCmdSpace, stop: .escape) != nil
              && HotkeyValidator.talkConflict(reservedCmdTab, stop: .escape) != nil,
              "Spotlight/App switcher combos are reserved")
        check(HotkeyValidator.stopConflict(reservedForceQuit, talk: .ctrlSpace) != nil
              && HotkeyValidator.stopConflict(reservedLock, talk: .ctrlSpace) != nil,
              "Force Quit / Lock Screen combos are reserved")
        if case .reservedSystem? = HotkeyValidator.talkConflict(reservedCmdSpace, stop: .escape) {
            check(true, "reserved conflict carries the system shortcut name")
        } else {
            check(false, "reserved conflict carries the system shortcut name")
        }

        // ---- Localized conflict messages follow Loc.lang immediately ----
        Loc.lang = .zh
        let zhSame = HotkeyConflict.sameAsOther.message(comboLabel: "⌃ Space")
        let zhMod = HotkeyConflict.talkNeedsModifier.message(comboLabel: "C")
        let zhStop = HotkeyConflict.stopNeedsModifierOrEscape.message(comboLabel: "C")
        let zhReserved = HotkeyConflict.reservedSystem(zh: "聚焦搜索", en: "Spotlight search").message(comboLabel: "⌘ Space")
        check(zhSame.contains("与另一个快捷键相同") && zhSame.contains("⌃ Space"), "zh same-combo conflict message", zhSame)
        check(zhMod.contains("需要包含修饰键") && zhStop.contains("只能是 Esc"), "zh modifier conflict messages")
        check(zhReserved.contains("系统占用") && zhReserved.contains("聚焦搜索"), "zh reserved conflict message", zhReserved)
        Loc.lang = .en
        let enSame = HotkeyConflict.sameAsOther.message(comboLabel: "⌃ Space")
        let enMod = HotkeyConflict.talkNeedsModifier.message(comboLabel: "C")
        let enStop = HotkeyConflict.stopNeedsModifierOrEscape.message(comboLabel: "C")
        let enReserved = HotkeyConflict.reservedSystem(zh: "聚焦搜索", en: "Spotlight search").message(comboLabel: "⌘ Space")
        check(enSame.contains("already used") && enMod.contains("modifier") && enStop.contains("must be Esc")
              && enReserved.contains("reserved by macOS") && enReserved.contains("Spotlight"),
              "en conflict messages localize", enSame)
        let issue = HotkeyRecordIssue(conflict: .talkNeedsModifier, comboLabel: "C")
        check(issue.message == enMod, "record issue message uses conflict + combo label")
        Loc.lang = .zh

        // ---- HotkeyMatcher ----
        check(HotkeyMatcher.matches(.ctrlSpace, keyCode: 49, modifiers: [.control])
              && !HotkeyMatcher.matches(.ctrlSpace, keyCode: 49, modifiers: [.control, .shift])
              && !HotkeyMatcher.matches(.ctrlSpace, keyCode: 50, modifiers: [.control]),
              "matcher requires exact keyCode + modifiers")
        let ctrlOpt = HotkeyCombo(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space")
        check(HotkeyMatcher.shouldEndTalk(talk: ctrlOpt, currentModifiers: [.control])
              && HotkeyMatcher.shouldEndTalk(talk: ctrlOpt, currentModifiers: [.option])
              && HotkeyMatcher.shouldEndTalk(talk: ctrlOpt, currentModifiers: [])
              && !HotkeyMatcher.shouldEndTalk(talk: ctrlOpt, currentModifiers: [.control, .option])
              && !HotkeyMatcher.shouldEndTalk(talk: ctrlOpt, currentModifiers: [.control, .option, .shift]),
              "talk ends when any of its modifiers is released")

        // ---- AppSettings: shortcuts & locale defaults/legacy ----
        let defaults = AppSettings()
        check(defaults.talkKey == nil && defaults.stopKey == nil
              && defaults.effectiveTalkCombo == .ctrlSpace && defaults.effectiveStopCombo == .escape,
              "default shortcuts are ⌃ Space / Esc")
        check(defaults.locale == SpeechLocale.auto, "speech locale defaults to auto")
        var legacy = AppSettings()
        legacy.hotkeyId = HotkeyOption.optionSpace.rawValue
        legacy.talkKey = nil
        check(legacy.effectiveTalkCombo == .optionSpace, "legacy hotkeyId preset still resolves")
        var custom = AppSettings()
        let customCombo = HotkeyCombo(keyCode: 2, modifiers: [.control, .option], keyLabel: "D")
        custom.effectiveTalkCombo = customCombo
        check(custom.talkKey == customCombo && custom.hotkeyId.isEmpty,
              "custom talk combo saved and clears legacy preset id")
        custom.effectiveTalkCombo = .optionSpace
        check(custom.hotkeyId == HotkeyOption.optionSpace.rawValue,
              "preset talk combo syncs legacy hotkeyId")
        let stopCombo = HotkeyCombo(keyCode: 53, modifiers: [.option, .command], keyLabel: "Esc")
        custom.effectiveStopCombo = stopCombo
        check(custom.effectiveStopCombo == stopCombo, "custom stop combo saved")
        if let data = try? JSONEncoder().encode(custom),
           let back = try? JSONDecoder().decode(AppSettings.self, from: data) {
            check(back.talkKey == HotkeyCombo.optionSpace && back.stopKey == stopCombo
                  && back.effectiveTalkCombo == .optionSpace && back.effectiveStopCombo == stopCombo,
                  "shortcut fields survive settings JSON round-trip")
        } else {
            check(false, "shortcut fields survive settings JSON round-trip")
        }
        var oldFlat = "{\"providerId\":\"deepseek\",\"modelId\":\"deepseek-chat\",\"hotkeyId\":\"ctrlSpace\",\"locale\":\"zh-CN\"}"
        if let encoded = try? JSONEncoder().encode(AppSettings()),
           var obj = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
            obj.removeValue(forKey: "talkKey")
            obj.removeValue(forKey: "stopKey")
            obj.removeValue(forKey: "localeVersion")
            obj["locale"] = "zh-CN"
            obj["hotkeyId"] = "ctrlSpace"
            if let data = try? JSONSerialization.data(withJSONObject: obj) {
                oldFlat = String(data: data, encoding: .utf8) ?? oldFlat
            }
        }
        if let oldData = oldFlat.data(using: .utf8),
           let oldDecoded = try? JSONDecoder().decode(AppSettings.self, from: oldData) {
            check(oldDecoded.talkKey == nil && oldDecoded.stopKey == nil
                  && oldDecoded.effectiveTalkCombo == .ctrlSpace && oldDecoded.effectiveStopCombo == .escape
                  && oldDecoded.localeVersion == nil && oldDecoded.locale == "zh-CN",
                  "older settings JSON without shortcut fields still decodes")
        } else {
            check(false, "older settings JSON without shortcut fields still decodes")
        }
        var oldZh = AppSettings()
        oldZh.locale = "zh-CN"
        oldZh.localeVersion = nil
        let migratedZh = SettingsStore.migrated(oldZh)
        check(migratedZh.locale == SpeechLocale.auto && migratedZh.localeVersion == 1,
              "legacy default zh-CN migrates to auto (follow interface language)")
        var oldEn = AppSettings()
        oldEn.locale = "en-US"
        oldEn.localeVersion = nil
        let migratedEn = SettingsStore.migrated(oldEn)
        check(migratedEn.locale == "en-US" && migratedEn.localeVersion == 1,
              "legacy explicit en-US choice stays pinned")
        let migratedAgain = SettingsStore.migrated(migratedZh)
        check(migratedAgain.locale == SpeechLocale.auto, "migration is idempotent")

        // ---- Hands-free replies are text-first (1.1.9 migration) ----
        var legacyRealtime = AppSettings()
        legacyRealtime.voiceRealtime = true
        legacyRealtime.speakReplies = true
        legacyRealtime.voiceRealtimeTextOnlyVersion = nil
        let migratedRealtime = SettingsStore.migrated(legacyRealtime)
        check(migratedRealtime.voiceRealtime == true && !migratedRealtime.speakReplies
              && migratedRealtime.voiceRealtimeTextOnlyVersion == 1,
              "legacy hands-free settings migrate to text-first replies once")
        var optedIn = migratedRealtime
        optedIn.speakReplies = true
        check(SettingsStore.migrated(optedIn).speakReplies,
              "migration keeps a later explicit Speak answers aloud choice")

        // ---- SpeechLocale ----
        Loc.lang = .zh
        check(SpeechLocale.effective(SpeechLocale.auto) == "zh-CN"
              && SpeechLocale.effective("") == "zh-CN"
              && SpeechLocale.effective("en-US") == "en-US",
              "auto speech locale resolves to zh-CN under Chinese UI")
        Loc.lang = .en
        check(SpeechLocale.effective(SpeechLocale.auto) == "en-US"
              && SpeechLocale.effective("zh-CN") == "zh-CN",
              "auto follows English UI while explicit language stays pinned")
        check(SpeechLocale.isAuto("auto") && SpeechLocale.isAuto("") && SpeechLocale.isAuto("AUTO")
              && !SpeechLocale.isAuto("en-US") && !SpeechLocale.isAuto("zh-CN"),
              "isAuto detection")
        check(SpeechLocale.supported.map { $0.code } == [SpeechLocale.auto, "zh-CN", "en-US"],
              "supported languages list auto + zh + en")
        Loc.lang = .zh
        check(SpeechLocale.displayName(for: SpeechLocale.auto) == "跟随界面语言"
              && SpeechLocale.displayName(for: "zh-CN") == "中文（普通话）",
              "language display names localize (zh)")
        Loc.lang = .en
        check(SpeechLocale.displayName(for: SpeechLocale.auto) == "Follow interface language"
              && SpeechLocale.displayName(for: "zh-CN") == "Chinese (Mandarin)",
              "language display names localize (en)")

        // ---- SpeechPermissionIssue ----
        Loc.lang = .zh
        check(SpeechPermissionIssue.microphone.message.contains("缺少麦克风权限")
              && SpeechPermissionIssue.microphone.message.contains("麦克风")
              && SpeechPermissionIssue.microphone.settingsAnchor == "Privacy_Microphone",
              "zh microphone permission message + anchor")
        check(SpeechPermissionIssue.speechRecognition.message.contains("缺少语音识别权限")
              && SpeechPermissionIssue.speechRecognition.settingsAnchor == "Privacy_SpeechRecognition",
              "zh speech recognition permission message + anchor")
        check(SpeechPermissionIssue.both.message.contains("麦克风与语音识别权限")
              && SpeechPermissionIssue.both.settingsAnchor == "Privacy",
              "zh combined permission message + anchor")
        Loc.lang = .en
        check(SpeechPermissionIssue.microphone.message.contains("Microphone")
              && SpeechPermissionIssue.speechRecognition.message.contains("Speech Recognition")
              && SpeechPermissionIssue.both.message.contains("Microphone and Speech Recognition"),
              "en permission messages localize")

        // ---- SpeechTiming ----
        check(SpeechTiming.silenceTimeout == 2.0 && SpeechTiming.maxDuration == 45.0
              && SpeechTiming.finalFallback > 0 && SpeechTiming.finalFallback < SpeechTiming.silenceTimeout
              && SpeechTiming.monitorInterval > 0 && SpeechTiming.monitorInterval < SpeechTiming.silenceTimeout
              && SpeechTiming.levelThreshold > 0 && SpeechTiming.levelThreshold < 1,
              "speech timing policy: 2 s silence, 45 s max, fast monitor")

        // ---- SpeechStateMachine ----
        var m = SpeechStateMachine()
        check(m.phase == .idle && m.partial.isEmpty, "state machine starts idle")
        check(m.handle(.start) == .requestPermissions && m.phase == .requestingPermission,
              "start asks for permissions first")
        check(m.handle(.start) == .none && m.phase == .requestingPermission,
              "duplicate start while requesting is ignored")
        check(m.handle(.permissionGranted) == .startCapture && m.phase == .starting,
              "granted permissions start capture")
        check(m.handle(.captureStarted) == .none && m.phase == .listening,
              "captureStarted enters listening")
        _ = m.handle(.partial("你"))
        check(m.phase == .listening && m.partial == "你", "partial updates while listening")
        _ = m.handle(.partial("你好"))
        check(m.partial == "你好", "later partial replaces earlier partial")
        check(m.handle(.start) == .none && m.phase == .listening,
              "start while listening is ignored")
        check(m.handle(.release) == .stopCapture && m.phase == .finishing,
              "release stops capture and enters finishing")
        check(m.handle(.partial("忽略")) == .none && m.partial == "你好",
              "partials during finishing are ignored")
        check(m.handle(.final("  你好，世界  ")) == .deliver("你好，世界") && m.phase == .idle && m.partial.isEmpty,
              "final delivers trimmed transcript and returns to idle")

        var mFallback = SpeechStateMachine()
        _ = mFallback.handle(.start)
        _ = mFallback.handle(.permissionGranted)
        _ = mFallback.handle(.captureStarted)
        _ = mFallback.handle(.partial("部分结果"))
        _ = mFallback.handle(.release)
        check(mFallback.handle(.final("   ")) == .deliver("部分结果"),
              "empty final falls back to the last partial transcript")

        var mEmpty = SpeechStateMachine()
        _ = mEmpty.handle(.start)
        _ = mEmpty.handle(.permissionGranted)
        _ = mEmpty.handle(.captureStarted)
        _ = mEmpty.handle(.release)
        check(mEmpty.handle(.final("")) == .idle && mEmpty.phase == .idle,
              "empty final with no partial returns to idle")

        var mSilence = SpeechStateMachine()
        _ = mSilence.handle(.start)
        _ = mSilence.handle(.permissionGranted)
        _ = mSilence.handle(.captureStarted)
        check(mSilence.handle(.silenceTimeout) == .stopCapture && mSilence.phase == .finishing,
              "2 s silence auto-finishes capture")
        var mMax = SpeechStateMachine()
        _ = mMax.handle(.start)
        _ = mMax.handle(.permissionGranted)
        _ = mMax.handle(.captureStarted)
        check(mMax.handle(.maxDuration) == .stopCapture && mMax.phase == .finishing,
              "max duration auto-finishes capture")
        check(mMax.handle(.release) == .none, "release while finishing is ignored")

        var mDenied = SpeechStateMachine()
        _ = mDenied.handle(.start)
        check(mDenied.handle(.permissionDenied(.both)) == .fail(.both) && mDenied.phase == .failed,
              "denied permissions enter failed state with localized issue")
        check(mDenied.handle(.start) == .requestPermissions && mDenied.phase == .requestingPermission,
              "failed state can retry")
        var mFail = SpeechStateMachine()
        _ = mFail.handle(.start)
        _ = mFail.handle(.permissionGranted)
        check(mFail.handle(.failure("boom")) == .failMessage("boom") && mFail.phase == .failed,
              "engine failure enters failed state with message")
        var mCancel = SpeechStateMachine()
        _ = mCancel.handle(.start)
        _ = mCancel.handle(.permissionGranted)
        _ = mCancel.handle(.captureStarted)
        _ = mCancel.handle(.partial("今天"))
        _ = mCancel.handle(.release)
        check(mCancel.handle(.cancel) == .resetAudio && mCancel.phase == .idle && mCancel.partial.isEmpty,
              "cancel during finishing resets audio and discards text")
        check(mCancel.handle(.final("今天")) == .none, "final after cancel is not delivered")
        check(mCancel.handle(.cancel) == .none, "cancel while idle is a no-op")
        var mStartCancel = SpeechStateMachine()
        _ = mStartCancel.handle(.start)
        check(mStartCancel.handle(.cancel) == .resetAudio && mStartCancel.phase == .idle,
              "cancel while waiting for permission resets to idle")

        // ---- Shared buffer level metering ----
        if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
           let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512),
           let ch = buf.floatChannelData?[0] {
            buf.frameLength = 512
            for i in 0..<512 { ch[i] = 0 }
            let silent = SpeechManager.level(from: buf) ?? -1
            for i in 0..<512 { ch[i] = 0.25 * sinf(Float(i) * 0.15) }
            let loud = SpeechManager.level(from: buf) ?? -1
            check(silent == 0 && loud > SpeechTiming.levelThreshold && loud <= 1,
                  "audio level: silence is 0, speech exceeds activity threshold", "silent=\(silent) loud=\(loud)")
        } else {
            check(false, "audio level buffer setup")
        }
        check(!SpeechManager.isRecognizerAvailable(locale: "xx-XX"),
              "unknown speech locale is not reported available")

        // ---- Long text segmentation & speed mapping ----
        let sentence = "这是一句比较长的中文句子，用来测试长文本分句排队播报。"
        let longText = String(repeating: sentence, count: 16)
        let chunks = VoiceSpeaker.segments(of: longText, maxLength: 60)
        check(chunks.count > 1 && chunks.allSatisfy { $0.count <= 60 },
              "long reply split into bounded chunks", "chunks=\(chunks.count)")
        check(chunks.joined() == longText, "segmentation preserves every character")
        check(VoiceSpeaker.segments(of: "   \n  ").isEmpty, "blank reply yields no chunks")
        check(VoiceSpeaker.segments(of: "短句。", maxLength: 60) == ["短句。"],
              "short reply stays one chunk")
        let hardSplit = VoiceSpeaker.segments(of: String(repeating: "长", count: 250), maxLength: 100)
        check(hardSplit.count == 3 && hardSplit.allSatisfy { $0.count <= 100 } && hardSplit.joined().count == 250,
              "single oversized sentence is hard-split")
        let mixed = "Hello world. This is Fledge! 你好，世界。"
        let mixedChunks = VoiceSpeaker.segments(of: mixed, maxLength: 20)
        check(mixedChunks.allSatisfy { $0.count <= 20 } && mixedChunks.count >= 2
              && mixedChunks.joined().contains("Fledge"),
              "mixed Chinese/English reply splits on sentence boundaries")
        let slow = VoiceSpeaker.utteranceRate(forSpeed: 0.7)
        let fast = VoiceSpeaker.utteranceRate(forSpeed: 1.4)
        let normal = VoiceSpeaker.utteranceRate(forSpeed: 1.0)
        check(slow < normal && normal < fast
              && slow >= AVSpeechUtteranceMinimumSpeechRate && fast <= AVSpeechUtteranceMaximumSpeechRate,
              "speech speed maps into utterance rate range")
        let silentSpeaker = VoiceSpeaker()
        silentSpeaker.stop()
        check(!silentSpeaker.speaking, "fresh speaker is not speaking after stop")

        // ---- Barge-in echo guard: own TTS echo is ignored, user speech stops playback ----
        check(AppModel.isOwnSpeechEcho("已点击", against: "已点击搜索框并完成输入")
              && AppModel.isOwnSpeechEcho("已点击搜索框", against: "已点击搜索框")
              && !AppModel.isOwnSpeechEcho("帮我打开设置", against: "已点击搜索框")
              && !AppModel.isOwnSpeechEcho("", against: "已点击搜索框"),
              "barge-in ignores own TTS echo but detects different user speech")

        // ---- Diagnostics include speech recognition permission ----
        let (diagLog, diagDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: diagDir) }
        let snapshot = PermissionSnapshot(screenRecording: true, accessibility: true, eventPosting: false,
                                          microphone: true, speechRecognition: true)
        let diag = Diagnostics.build(settings: AppSettings(), permissions: snapshot, audit: diagLog,
                                     localVoiceInstalled: false, secrets: [])
        check(diag.contains("speechRecognition: true") && diag.contains("microphone: true")
              && diag.contains("localVoice: false"),
              "diagnostics snapshot includes speech recognition permission")
        Loc.lang = originalLang
    }

    // MARK: Streaming scanner, IO debounce, cancellation & lifecycle

    /// Incremental line scanner equivalence plus debounced/background
    /// persistence for settings, history and audit entries.
    private static func testStreamingAndPersistence() {
        print("[streaming & persistence]")

        // --- StreamingLineBuffer: identical semantics to drainLines ---
        let sample = "click \"搜索框\"\r\nsay \"你好\"\n\ndone \"ok\"\npartial"
        var legacy = sample
        let legacyLines = CommandParser.drainLines(from: &legacy)
        var scanner = CommandParser.StreamingLineBuffer()
        var streamed: [String] = []
        for ch in sample { streamed += scanner.append(String(ch)) }
        check(streamed == legacyLines, "scanner matches drainLines char-by-char", "\(streamed) vs \(legacyLines)")
        check(scanner.tail == legacy, "scanner keeps identical unfinished tail", scanner.tail)

        var scanner2 = CommandParser.StreamingLineBuffer()
        var lines2: [String] = []
        for chunk in ["click ", "\"搜索", "框\"\r", "\n", "say \"你好\"\n", "done"] {
            lines2 += scanner2.append(chunk)
        }
        check(lines2.count == 1 && lines2.first == legacyLines.first && scanner2.tail == "done",
              "scanner handles multi-byte chunks, split CRLF and tail", "\(lines2) tail=\(scanner2.tail)")
        check(scanner2.append("") == [] && scanner2.append(" \"ok\"\n").count == 1,
              "scanner tolerates empty and trailing-newline deltas")

        // 1000-char payload in single-character deltas (the baseline bench shape).
        let payload = "done \"" + String(repeating: "字", count: 990) + "\"\n"
        // Measure old per-delta drain vs incremental scanner (informational).
        var legacyBuf = ""
        var legacyOut: [String] = []
        let t0 = DispatchTime.now().uptimeNanoseconds
        for ch in payload {
            legacyBuf += String(ch)
            legacyOut += CommandParser.drainLines(from: &legacyBuf)
        }
        let oldMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        var scan = CommandParser.StreamingLineBuffer()
        var newOut: [String] = []
        let t1 = DispatchTime.now().uptimeNanoseconds
        for ch in payload {
            newOut += scan.append(String(ch))
        }
        let newMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000
        check(oldMs > 0 && newMs > 0 && newOut == legacyOut && newOut.count == 1 && scan.tail.isEmpty,
              "scanner produces the same 1000-char line in single-char deltas")
        print(String(format: "  INFO  1000-char single-char deltas: legacy drain %.2f ms, scanner %.3f ms", oldMs, newMs))

        // --- Settings / history persistence: off-main, debounced, coalesced ---
        let suiteName = "fledge.selftest.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            check(false, "isolated defaults suite created")
            return
        }
        let savedDefaults = SettingsStore.defaults
        SettingsStore.defaults = ud
        defer {
            SettingsStore.flush()
            SettingsStore.defaults = savedDefaults
            ud.removePersistentDomain(forName: suiteName)
        }

        var s = AppSettings()
        s.modelId = "model-A"
        s.temperature = 0.7
        s.voiceRealtimeTextOnlyVersion = 1
        SettingsStore.save(s)
        check(ud.data(forKey: SettingsStore.settingsKey) == nil,
              "settings save is debounced (nothing written synchronously)")
        SettingsStore.flush()
        check(SettingsStore.load() == s, "flushed settings decode back unchanged")

        var s2 = s
        s2.modelId = "model-B"
        var s3 = s
        s3.modelId = "model-C"
        SettingsStore.save(s2)
        SettingsStore.save(s3)
        SettingsStore.flush()
        check(SettingsStore.load().modelId == "model-C", "rapid settings saves coalesce to the latest")

        var s4 = s
        s4.modelId = "model-auto"
        SettingsStore.save(s4)
        let autoWritten = runUntil(timeout: 2) { SettingsStore.load().modelId == "model-auto" }
        check(autoWritten, "debounced settings write lands in the background")

        var s5 = s
        s5.modelId = "model-wipe"
        SettingsStore.save(s5)
        let (wipeAudit, wipeDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: wipeDir) }
        SettingsStore.wipeAll(defaults: ud, audit: wipeAudit, deleteKeys: {})
        _ = runUntil(timeout: 0.45) { false }
        check(ud.object(forKey: SettingsStore.settingsKey) == nil,
              "wipeAll discards pending writes (no resurrection)")

        func rec(_ title: String) -> TaskRecord {
            TaskRecord(title: title, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                       duration: 1, mode: .dryRun, modelLabel: "mock", answer: "ok",
                       outcome: .done, steps: [])
        }
        SettingsStore.saveHistory([rec("h1"), rec("h2")])
        check(ud.data(forKey: SettingsStore.historyKey) == nil,
              "history save is debounced (nothing written synchronously)")
        SettingsStore.flush()
        let loadedHistory = SettingsStore.loadHistory()
        check(loadedHistory.count == 2 && loadedHistory.first?.title == "h1",
              "flushed history decodes back", "count=\(loadedHistory.count)")

        SettingsStore.saveHistory([rec("h3")])
        SettingsStore.clearHistory()
        _ = runUntil(timeout: 0.45) { false }
        check(ud.object(forKey: SettingsStore.historyKey) == nil,
              "clearHistory cancels a pending history write")

        // --- Audit log: async background writes, masking, rotation, clear ---
        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        let (alog, adir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: adir) }
        for i in 0..<20 {
            alog.recordAsync(mode: .background, kind: .click, arg: "entry-\(i)", decision: "allow",
                             elapsedMs: i, result: "done", now: fixed.addingTimeInterval(Double(i)))
        }
        let asyncText = alog.recentText() // synchronises with the writer queue
        let asyncLines = asyncText.split(separator: "\n", omittingEmptySubsequences: true)
        let decoded = asyncLines.compactMap { try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8)) }
        check(asyncLines.count == 20 && decoded.count == 20 && decoded.last?.arg == "entry-19",
              "async audit entries are written before recentText returns", "lines=\(asyncLines.count)")
        let aPerms = (try? FileManager.default.attributesOfItem(atPath: alog.fileURL.path))?[.posixPermissions] as? NSNumber
        check(aPerms?.intValue == 0o600, "async audit writer creates file with 0600",
              "mode=\(String(aPerms?.intValue ?? -1, radix: 8))")

        let (mlog, mdir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: mdir) }
        mlog.recordAsync(mode: .background, kind: .type, arg: "hunter2", decision: "allow",
                         result: "done", isSecure: true, now: fixed)
        mlog.recordAsync(mode: .background, kind: .type, arg: "secret text", decision: "allow",
                         result: "done", privateMode: true, now: fixed)
        let maskedText = mlog.recentText()
        check(!maskedText.contains("hunter2") && !maskedText.contains("secret text") && maskedText.contains("••••"),
              "async audit path masks secure/private arguments", maskedText)

        let arotDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("fledge-selftest-arot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: arotDir) }
        let arot = AuditLog(directory: arotDir, maxBytes: 700, maxFiles: 5)
        for i in 0..<40 {
            arot.recordAsync(mode: .background, kind: .click, arg: "async-\(i)", decision: "allow",
                             elapsedMs: i, result: "done", now: fixed.addingTimeInterval(Double(i)))
        }
        arot.flush()
        let aNames = ((try? FileManager.default.contentsOfDirectory(atPath: arotDir.path)) ?? []).sorted()
        var aSizesOK = true
        for n in aNames {
            let sz = ((try? FileManager.default.attributesOfItem(atPath: arotDir.appendingPathComponent(n).path))?[.size] as? NSNumber)?.intValue ?? 0
            if sz > 700 { aSizesOK = false }
        }
        check(aNames == ["audit.jsonl", "audit.jsonl.1", "audit.jsonl.2", "audit.jsonl.3", "audit.jsonl.4"] && aSizesOK,
              "async audit rotation keeps 5 files within maxBytes", "\(aNames)")
        arot.recordAsync(mode: .dryRun, kind: .click, arg: "before-clear", decision: "allow", result: "done", now: fixed)
        arot.clear()
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: arotDir.path))?.filter { $0.hasPrefix("audit.jsonl") } ?? []
        check(remaining.isEmpty, "clear() removes files after queued async writes", "\(remaining)")
    }

    /// Superseded runs and stop() must emit exactly one `.finished` and never
    /// deliver stale callbacks into a newer task.
    private static func testEngineCancellation(url: String) {
        print("[cancellation]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom, modelId: "mock-model", modelName: "Mock",
            baseURL: url, apiKey: "test-key", vision: false, isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 30

        // --- stop() during a slow stream ---
        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var finished: [TaskOutcome] = []
        var answers = 0
        engine.onEvent = { event in
            switch event {
            case .finished(let o): finished.append(o)
            case .answer: answers += 1
            default: break
            }
        }
        let slowReq = EngineRequest(prompt: "bench-slow", resolved: resolved, mode: .dryRun,
                                    settings: settings, screenshotData: nil, screenSummary: "bench")
        engine.run(slowReq)
        let sawOutput = runUntil(timeout: 4) { answers >= 1 }
        check(sawOutput, "slow streaming task produced output before stop")
        engine.stop()
        engine.stop() // double stop must not duplicate callbacks
        let stopped = runUntil(timeout: 4) { finished.count >= 1 }
        _ = runUntil(timeout: 0.4) { finished.count >= 2 }
        check(stopped && finished == [.stopped], "stop() emits exactly one .finished(.stopped)", "finished=\(finished)")
        check(!engine.running && !engine.isActive, "engine is inactive after stop")
        auditLog.flush()

        // --- run() while a previous run is still winding down ---
        let engine2 = AgentEngine()
        let (audit2, dir2) = tempAudit()
        defer { try? FileManager.default.removeItem(at: dir2) }
        engine2.audit = audit2
        var finished2: [TaskOutcome] = []
        var answers2: [String] = []
        engine2.onEvent = { event in
            switch event {
            case .finished(let o): finished2.append(o)
            case .answer(let a): answers2.append(a)
            default: break
            }
        }
        engine2.run(slowReq)
        let startedOld = runUntil(timeout: 4) { !answers2.isEmpty }
        check(startedOld, "first run is streaming before supersession")
        let quickReq = EngineRequest(prompt: "bench-quick", resolved: resolved, mode: .dryRun,
                                     settings: settings, screenshotData: nil, screenSummary: "bench")
        engine2.run(quickReq)
        let done = runUntil(timeout: 4) { finished2.contains(.done) }
        _ = runUntil(timeout: 0.5) { finished2.count >= 2 }
        check(done && finished2 == [.done], "superseding run emits only the new .finished(.done)", "finished=\(finished2)")
        check(answers2.last?.contains("ok") == true, "stale stream cannot overwrite the new answer",
              "last=\(answers2.last ?? "nil")")
        check(!engine2.running && !engine2.isActive, "engine inactive after superseded run")
        audit2.flush()
    }

    /// Confirmation flow: risky actions ask first; declining stops the task
    /// cleanly (one confirmation only, no retry loop), and pointer/keyboard
    /// activity around the confirmation panel never aborts the task.
    private static func testConfirmationFlow(url: String) {
        print("[confirmation]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        check(AppModel.humanInputShouldPause(isRunning: true, mode: .drive, pointerPause: true, inputSuppressed: false),
              "human input pauses a running Drive task normally")
        check(!AppModel.humanInputShouldPause(isRunning: true, mode: .drive, pointerPause: true, inputSuppressed: true),
              "human input is ignored while a confirmation panel is open")
        check(!AppModel.humanInputShouldPause(isRunning: true, mode: .dryRun, pointerPause: true, inputSuppressed: false),
              "dry-run tasks never pause on human input")

        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom, modelId: "mock-model", modelName: "Mock",
            baseURL: url, apiKey: "test-key", vision: false, isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = true
        settings.mode = .drive
        settings.allowDrive = true
        settings.pointerPause = true
        settings.maxSteps = 30

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var finished: [TaskOutcome] = []
        var stepUpdates: [StepRecord] = []
        var confirms: [(SafetyCategory, String)] = []
        engine.onEvent = { event in
            switch event {
            case .stepUpdated(let s): stepUpdates.append(s)
            case .finished(let o): finished.append(o)
            default: break
            }
        }
        engine.confirmHandler = { _, category, reason in
            confirms.append((category, reason))
            return .deny
        }
        let req = EngineRequest(prompt: "确认任务", resolved: resolved, mode: .drive,
                                settings: settings, screenshotData: nil, screenSummary: "test")
        engine.run(req)
        let stopped = runUntil(timeout: 8) { !finished.isEmpty }
        check(stopped && finished == [.stopped] && !engine.running,
              "declining a confirmation stops the task cleanly (no retry or deadlock)",
              "finished=\(finished) running=\(engine.running)")
        check(confirms.count == 1 && confirms.first?.0 == .publishing,
              "risky action asks for confirmation once in Drive mode before acting",
              "confirms=\(confirms.count) category=\(String(describing: confirms.first?.0))")
        check(stepUpdates.contains { $0.status == .skipped && $0.detail.contains("拒绝") },
              "declined step is marked skipped with an explicit reason",
              "updates=\(stepUpdates.map { "\($0.status):\($0.detail)" })")
        auditLog.flush()
    }

    /// AppModel-level task lifecycle with isolated defaults + temp audit log:
    /// consecutive tasks finish once each, history persists through the
    /// debounced writer, and stop() mid-task leaves the model reusable.
    private static func testAppModelLifecycle(url: String) {
        print("[app lifecycle]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let suiteName = "fledge.selftest.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            check(false, "isolated defaults suite created for AppModel")
            return
        }
        let savedDefaults = SettingsStore.defaults
        SettingsStore.defaults = ud
        let savedLookup = KeychainStore.lookupOverride
        KeychainStore.lookupOverride = { _ in "" }
        defer {
            KeychainStore.lookupOverride = savedLookup
            SettingsStore.flush()
            SettingsStore.defaults = savedDefaults
            ud.removePersistentDomain(forName: suiteName)
        }

        let model = AppModel()
        let (auditLog, auditDir) = tempAudit()
        defer {
            auditLog.flush()
            try? FileManager.default.removeItem(at: auditDir)
        }
        model.engine.audit = auditLog
        var s = model.settings
        s.providerId = "custom"
        s.modelId = "mock-model"
        s.mode = .dryRun
        s.confirmRisky = false
        s.captureVision = false
        s.saveHistory = true
        s.auditEnabled = true
        s.baseURLOverrides["custom"] = url
        model.settings = s

        var allDone = true
        for i in 0..<5 {
            model.ask("bench-quick \(i)")
            let finished = runUntil(timeout: 6) { !model.isRunning && model.sessions.count == i + 1 }
            if !finished || model.runState != .ready { allDone = false }
        }
        check(allDone && model.sessions.count == 5, "five consecutive AppModel tasks finish once each",
              "sessions=\(model.sessions.count) state=\(model.runState)")
        SettingsStore.flush()
        let persisted = SettingsStore.loadHistory()
        check(persisted.count == 5 && persisted.first?.title == "bench-quick 4",
              "history persisted through debounced background writer", "count=\(persisted.count)")
        auditLog.flush()
        let entries = auditLog.recentText().split(separator: "\n").count
        check(entries >= 5, "async audit recorded AppModel task entries", "entries=\(entries)")

        // stop() mid-task → exactly one new stopped session, then run again.
        let beforeStop = model.sessions.count
        model.ask("bench-slow")
        let streaming = runUntil(timeout: 4) { !model.answer.isEmpty }
        model.stop()
        let stopped = runUntil(timeout: 4) { !model.isRunning && model.sessions.count == beforeStop + 1 }
        check(streaming && stopped && model.sessions.first?.outcome == .stopped && model.runState == .stopped,
              "AppModel.stop() finishes the task once as stopped",
              "streaming=\(streaming) outcome=\(String(describing: model.sessions.first?.outcome)) state=\(model.runState) sessions=\(model.sessions.count)")
        model.ask("bench-quick after-stop")
        let restarted = runUntil(timeout: 6) { !model.isRunning && model.sessions.count == beforeStop + 2 }
        check(restarted && model.sessions.first?.outcome == .done && model.answer.contains("ok"),
              "AppModel is reusable after stop()", "answer=\(model.answer.debugDescription)")
        _ = runUntil(timeout: 0.3) { false }
        check(model.sessions.count == beforeStop + 2, "no duplicate session/callback after stop and rerun",
              "sessions=\(model.sessions.count)")

        // Confirmation panel state: pending state suppresses human input, and
        // denying clears the panel with an explicit reason + grace window.
        let sampleStep = StepRecord(index: 1, raw: "click \"发送\"", kind: .click,
                                    summary: "click 发送", detail: "", status: .waiting)
        model.lastError = nil
        model.pendingConfirm = PendingConfirm(id: UUID(), step: sampleStep, category: .publishing,
                                              reason: "确认发送", deadline: Date().addingTimeInterval(30))
        check(model.isHumanInputSuppressed, "pending confirmation suppresses human-input pause")
        model.denyPendingConfirm()
        check(model.pendingConfirm == nil && (model.lastError ?? "").contains("拒绝") && model.isHumanInputSuppressed,
              "denying confirmation clears pending state, reports the reason and keeps a short grace window",
              "error=\(model.lastError ?? "nil") suppressed=\(model.isHumanInputSuppressed)")
        model.resolveConfirm(.deny)
        check((model.lastError ?? "").contains("拒绝"),
              "an already-resolved confirmation cannot overwrite the explicit reason")
    }

    // MARK: - Same-session context memory

    /// Context memory: dialogue + key task state + preferences reach the next
    /// instruction in the same session, persist locally, and pause/clear with
    /// the privacy switches. Also verifies the memory block never carries
    /// system permission state (e.g. event posting).
    private static func testContextMemory(url: String) {
        print("[context memory]")
        // Pure rules first: defaults, preference extraction, bounds, rendering.
        check(AppSettings().contextMemoryOn && AppSettings().contextMemory == nil,
              "context memory defaults on and older settings decode as on")
        check(MemoryRecorder.explicitPreference(in: "以后回答尽量简短") != nil
              && MemoryRecorder.explicitPreference(in: "From now on keep answers short") != nil
              && MemoryRecorder.explicitPreference(in: "打开设置") == nil,
              "explicit preference statements are detected (zh/en) while ordinary requests are not")
        var bounded = ConversationMemory(sessionID: UUID(), startedAt: Date(), updatedAt: Date())
        for i in 0..<12 {
            bounded = MemoryRecorder.updated(bounded,
                                             prompt: "round \(i) " + String(repeating: "长", count: 600),
                                             reply: String(repeating: "回", count: 800),
                                             outcome: .done, mode: .dryRun, steps: [],
                                             language: "zh", preferredMode: .dryRun, speakReplies: false)
        }
        check(bounded.turns.count == ConversationMemory.maxTurns
              && bounded.turns.first?.prompt.hasPrefix("round 4") == true
              && (bounded.turns.last?.prompt.count ?? 0) <= ConversationMemory.maxPromptChars
              && (bounded.turns.last?.reply.count ?? 0) <= ConversationMemory.maxReplyChars,
              "memory keeps the newest 8 turns and bounds prompt/reply lengths",
              "turns=\(bounded.turns.count) first=\(bounded.turns.first?.prompt.prefix(10) ?? "")")
        var manyNotes = ConversationMemory(sessionID: UUID(), startedAt: Date(), updatedAt: Date())
        for i in 0..<9 {
            manyNotes = MemoryRecorder.updated(manyNotes, prompt: "以后偏好 \(i)", reply: "ok", outcome: .done,
                                               mode: .dryRun, steps: [], language: "zh",
                                               preferredMode: .drive, speakReplies: true)
        }
        check(manyNotes.preferences.notes.count == ConversationMemory.maxNotes
              && manyNotes.preferences.preferredMode == .drive
              && manyNotes.preferences.speakReplies,
              "preference notes are capped and settings preferences are refreshed",
              "notes=\(manyNotes.preferences.notes.count)")
        check(PromptBuilder.memorySection(nil).isEmpty
              && PromptBuilder.memorySection(ConversationMemory()).isEmpty,
              "empty memory injects nothing")
        let seededStep = StepRecord(index: 1, raw: "click 12 34", kind: .click, summary: "点击 (12, 34)",
                                    detail: "预演：将点击 (12, 34)", status: .done, elapsedMs: 3)
        let seeded = MemoryRecorder.updated(nil, prompt: "以后回答尽量简短", reply: "种子回复 seed-x",
                                            outcome: .done, mode: .dryRun, steps: [seededStep],
                                            language: "zh", preferredMode: .dryRun, speakReplies: false)
        let rendered = PromptBuilder.memorySection(seeded)
        check(rendered.contains("同一会话上下文记忆") && rendered.contains("种子回复 seed-x")
              && rendered.contains("(12, 34)") && rendered.contains("明确偏好")
              && !rendered.lowercased().contains("eventposting")
              && !rendered.contains("事件注入") && !rendered.contains("Event Posting"),
              "memory block carries dialogue, task state and preferences but no permission state",
              "len=\(rendered.count)")

        // End-to-end through AppModel + mock planner.
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }
        let suiteName = "fledge.selftest.memory.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            check(false, "isolated defaults suite created for context memory")
            return
        }
        let savedDefaults = SettingsStore.defaults
        SettingsStore.defaults = ud
        let savedLookup = KeychainStore.lookupOverride
        KeychainStore.lookupOverride = { _ in "" }
        defer {
            KeychainStore.lookupOverride = savedLookup
            SettingsStore.flush()
            SettingsStore.defaults = savedDefaults
            ud.removePersistentDomain(forName: suiteName)
        }
        let (auditLog, auditDir) = tempAudit()
        defer {
            auditLog.flush()
            try? FileManager.default.removeItem(at: auditDir)
        }
        let model = AppModel()
        model.engine.audit = auditLog
        var s = model.settings
        s.providerId = "custom"
        s.modelId = "mock-model"
        s.mode = .dryRun
        s.confirmRisky = false
        s.captureVision = false
        s.saveHistory = true
        s.auditEnabled = false
        s.privateMode = false
        s.baseURLOverrides["custom"] = url
        model.settings = s

        check(model.memory == nil && model.memoryActive && model.memoryTurnCount == 0,
              "fresh session starts with no memory and memory active by default")

        model.ask("记忆任务：以后回答尽量简短")
        let firstDone = runUntil(timeout: 6) { !model.isRunning && model.memoryTurnCount == 1 }
        check(firstDone && model.answer.contains("记忆种子已记录")
              && model.memory?.lastTask?.outcome == .done
              && model.memory?.lastTask?.steps.contains(where: {
                  $0.detail.contains("(12, 34)") || $0.summary.contains("(12, 34)")
              }) == true
              && model.memory?.preferences.notes.contains("记忆任务：以后回答尽量简短") == true,
              "first task records reply, key step state and explicit preference into memory",
              "done=\(firstDone) turns=\(model.memoryTurnCount) answer=\(model.answer.debugDescription)")
        let persistedFirst = MemoryStore.load()
        check(persistedFirst?.turns.count == 1 && persistedFirst?.preferences.notes.count == 1,
              "memory persists locally with the session history", "persisted=\(persistedFirst?.turns.count ?? -1)")

        model.ask("记忆任务：继续上一步")
        let secondDone = runUntil(timeout: 6) { !model.isRunning && model.memoryTurnCount == 2 }
        check(secondDone && model.answer.contains("MEM_OK d=1 t=1 p=1"),
              "follow-up instruction receives earlier dialogue, last task state and preferences",
              "done=\(secondDone) answer=\(model.answer.debugDescription)")
        check(model.memory?.turns.first?.prompt == "记忆任务：以后回答尽量简短"
              && model.memory?.lastTask?.prompt == "记忆任务：继续上一步"
              && model.memory?.turns.count == 2,
              "turns stay chronological and the latest task state updates",
              "turns=\(String(describing: model.memory?.turns.map { $0.prompt }))")

        var off = model.settings
        off.contextMemory = false
        model.settings = off
        model.ask("记忆任务：关闭记忆后")
        let offDone = runUntil(timeout: 6) { !model.isRunning && model.memoryTurnCount == 2 }
        check(offDone && !model.answer.contains("MEM_OK") && !model.memoryActive,
              "turning context memory off neither injects nor records anything",
              "done=\(offDone) answer=\(model.answer.debugDescription) turns=\(model.memoryTurnCount)")

        var priv = model.settings
        priv.contextMemory = true
        priv.privateMode = true
        model.settings = priv
        model.ask("记忆任务：隐私模式")
        let privDone = runUntil(timeout: 6) { !model.isRunning }
        _ = runUntil(timeout: 0.4) { false }
        check(privDone && !model.answer.contains("MEM_OK") && model.memoryTurnCount == 2 && !model.memoryActive,
              "Private mode pauses memory injection and recording",
              "done=\(privDone) answer=\(model.answer.debugDescription) turns=\(model.memoryTurnCount)")

        var normal = model.settings
        normal.privateMode = false
        model.settings = normal
        model.startNewSession()
        check(model.memory == nil && model.memoryTurnCount == 0 && MemoryStore.load() == nil,
              "New session clears the stored context memory")
        model.ask("记忆任务：新会话")
        let freshDone = runUntil(timeout: 6) { !model.isRunning && model.memoryTurnCount == 1 }
        check(freshDone && !model.answer.contains("MEM_OK")
              && model.memory?.turns.first?.prompt == "记忆任务：新会话",
              "after New session the next instruction starts without older turns",
              "done=\(freshDone) answer=\(model.answer.debugDescription)")

        var noSave = model.settings
        noSave.saveHistory = false
        model.settings = noSave
        model.clearHistory()
        check(model.memory == nil && MemoryStore.load() == nil && model.sessions.isEmpty,
              "clearing history also clears context memory")
        model.ask("记忆任务：以后回答尽量简短")
        let memOnlyDone = runUntil(timeout: 6) { !model.isRunning && model.memoryTurnCount == 1 }
        check(memOnlyDone && MemoryStore.load() == nil && model.memoryTurnCount == 1,
              "with history saving off memory works in-process but is not persisted",
              "done=\(memOnlyDone) persisted=\(MemoryStore.load() != nil)")

        // Wipe removes the persisted memory blob as well (isolated suite only).
        MemoryStore.save(model.memory)
        SettingsStore.wipeAll(defaults: ud, audit: auditLog, deleteKeys: {})
        check(ud.data(forKey: MemoryStore.key) == nil && MemoryStore.load() == nil,
              "wipeAll removes the persisted context memory")
    }

    // MARK: - On-demand camera

    private static func makeTestCGImage(width: Int = 64, height: Int = 48) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Main menu Edit items (⌘C/⌘V/⌘X/⌘A/⌘Z dispatch), the local plain
    /// Control+C/V mapping, secure-field guard and reserved hotkey combos.
    private static func testEditingShortcuts() {
        print("[editing]")
        // AppKit dispatches ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z via the main menu's Edit
        // items; a code-built menu-bar app has no main menu until we install one.
        let menu = AppMainMenu.build(settingsTarget: nil, settingsAction: nil)
        check(menu.items.count >= 2 && menu.items[1].submenu?.identifier == AppMainMenu.editMenuIdentifier,
              "main menu includes the Edit submenu")
        let edit = menu.items[1].submenu
        func named(_ selector: String) -> NSMenuItem? {
            edit?.items.first { $0.action.map(NSStringFromSelector) == selector }
        }
        let copy = named("copy:")
        let paste = named("paste:")
        let cut = named("cut:")
        let selectAll = named("selectAll:")
        let undo = named("undo:")
        check(copy?.keyEquivalent == "c" && paste?.keyEquivalent == "v"
              && cut?.keyEquivalent == "x" && selectAll?.keyEquivalent == "a"
              && undo?.keyEquivalent == "z",
              "Edit menu wires Copy/Paste/Cut/Select All/Undo key equivalents",
              "\(String(describing: copy?.keyEquivalent)) \(String(describing: paste?.keyEquivalent))")
        check(copy?.keyEquivalentModifierMask == [.command]
              && paste?.keyEquivalentModifierMask == [.command]
              && cut?.keyEquivalentModifierMask == [.command]
              && selectAll?.keyEquivalentModifierMask == [.command]
              && undo?.keyEquivalentModifierMask == [.command],
              "editing shortcuts use ⌘ with no extra modifiers")
        let redo = named("redo:")
        check(redo?.keyEquivalent == "z" && redo?.keyEquivalentModifierMask == [.command, .shift],
              "Redo uses ⇧⌘Z")
        check(named("delete:") != nil, "Edit menu includes Delete")
        let editItems = edit?.items.filter { $0.action != nil } ?? []
        check(!editItems.isEmpty && editItems.allSatisfy { $0.target == nil },
              "Edit items target First Responder so validation and clipboard stay with the focused control")

        check(TextEditingShortcuts.action(keyCode: 8, modifiers: [.control]) == .copy,
              "plain Control+C maps to copy")
        check(TextEditingShortcuts.action(keyCode: 9, modifiers: [.control]) == .paste,
              "plain Control+V maps to paste")
        check(TextEditingShortcuts.action(keyCode: 8, modifiers: [.control, .capsLock]) == .copy,
              "Caps Lock does not block Control+C")
        check(TextEditingShortcuts.action(keyCode: 8, modifiers: [.command]) == nil
              && TextEditingShortcuts.action(keyCode: 9, modifiers: [.command]) == nil,
              "Command+C / Command+V are left to the native Edit menu")
        check(TextEditingShortcuts.action(keyCode: 9, modifiers: [.command, .control, .shift]) == nil
              && TextEditingShortcuts.action(keyCode: 8, modifiers: [.control, .shift]) == nil
              && TextEditingShortcuts.action(keyCode: 8, modifiers: [.control, .option]) == nil,
              "mixed control combinations are untouched")
        check(TextEditingShortcuts.action(keyCode: 8, modifiers: []) == nil
              && TextEditingShortcuts.action(keyCode: 0, modifiers: [.control]) == nil,
              "plain typing and other Control keys are untouched")

        let editable = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 30))
        editable.isEditable = true
        let readonly = NSTextView(frame: .zero)
        readonly.isEditable = false
        check(TextEditingShortcuts.isEditableTextResponder(editable), "editable text view is recognized")
        check(!TextEditingShortcuts.isEditableTextResponder(readonly)
              && !TextEditingShortcuts.isEditableTextResponder(NSButton(frame: .zero))
              && !TextEditingShortcuts.isEditableTextResponder(nil),
              "read-only views, buttons and no responder are never intercepted")
        check(!TextEditingShortcuts.handle(.copy, responder: readonly)
              && !TextEditingShortcuts.handle(.paste, responder: nil),
              "copy/paste handling refuses non-editable responders")
        check(!TextEditingShortcuts.isSecureTextResponder(NSTextField(frame: .zero))
              && !TextEditingShortcuts.isSecureTextResponder(editable),
              "normal fields are not treated as secure")
        let cmdC = HotkeyCombo(keyCode: 8, modifiers: [.command], keyLabel: "C")
        let ctrlV = HotkeyCombo(keyCode: 9, modifiers: [.control], keyLabel: "V")
        check(HotkeyValidator.talkConflict(cmdC, stop: .escape) != nil
              && HotkeyValidator.talkConflict(ctrlV, stop: .escape) != nil
              && HotkeyValidator.stopConflict(cmdC, talk: .ctrlSpace) != nil,
              "clipboard shortcuts cannot be recorded as talk or stop keys")
    }

    /// Pure camera snapshot pieces: idle-by-default state, device selection,
    /// frame scaling / JPEG, one-shot capture outcome handling (testMode: no
    /// real hardware or permission dialog), settings privacy switch,
    /// natural-language intent, camera prompts, permission kind and
    /// diagnostics. Never touches real camera hardware or triggers a prompt.
    private static func testCamera() {
        print("[camera]")
        // ---- idle by default: constructing the snapshotter never starts capture ----
        let cam = CameraManager()
        check(cam.state == .idle && !cam.isBusy && !cam.isCapturing && cam.lastProblem == nil,
              "camera snapshotter starts idle and holds no frames")

        // ---- device selection prefers a real built-in camera over virtual ones ----
        let obs = CameraDeviceSelection.Candidate(uniqueID: "obs", isBuiltIn: false, isVirtual: true)
        let ext = CameraDeviceSelection.Candidate(uniqueID: "ext", isBuiltIn: false, isVirtual: false)
        let builtIn = CameraDeviceSelection.Candidate(uniqueID: "face", isBuiltIn: true, isVirtual: false)
        check(CameraDeviceSelection.pick([obs, ext, builtIn]) == builtIn, "camera selection prefers built-in camera over virtual camera")
        check(CameraDeviceSelection.pick([obs, ext]) == ext, "camera selection falls back to a real external camera")
        check(CameraDeviceSelection.pick([obs]) == obs, "camera selection uses whatever exists as last resort")
        check(CameraDeviceSelection.pick([]) == nil, "camera selection handles no candidates")
        check(CameraDeviceSelection.isVirtualName("OBS Virtual Camera") && CameraDeviceSelection.isVirtualName("虚拟摄像头")
              && !CameraDeviceSelection.isVirtualName("FaceTime HD Camera"),
              "virtual camera name heuristic")

        // ---- frame processing: downscale + JPEG ----
        guard let src = makeTestCGImage(width: 64, height: 48) else {
            check(false, "camera test image generated")
            return
        }
        let scaled = CameraFrameProcessor.scaledImage(from: src, maxEdge: 32)
        check(scaled?.width == 32 && scaled?.height == 24, "camera frame downscales to fit max edge",
              "got \(String(describing: scaled?.width))x\(String(describing: scaled?.height))")
        let unscaled = CameraFrameProcessor.scaledImage(from: src, maxEdge: 500)
        check(unscaled?.width == 64 && unscaled?.height == 48, "camera frame is never upscaled")
        if let scaled, let jpeg = ScreenCaptureService.jpegData(from: scaled, quality: 0.6) {
            check(jpeg.count > 32 && jpeg.prefix(2) == Data([0xFF, 0xD8]), "camera frame encodes as JPEG", "bytes=\(jpeg.count)")
        } else {
            check(false, "camera frame encodes as JPEG")
        }
        // Full pixel-buffer path (CIImage → CGImage → JPEG).
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let pbStatus = CVPixelBufferCreate(kCFAllocatorDefault, 64, 48, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        if pbStatus == kCVReturnSuccess, let pb {
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                memset(base, 0x80, CVPixelBufferGetDataSize(pb))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            let ci = CIContext(options: [CIContextOption.useSoftwareRenderer: true])
            let processed = CameraFrameProcessor.process(pixelBuffer: pb, maxEdge: 32, quality: 0.6, context: ci)
            check(processed?.image.width == 32 && processed?.image.height == 24
                  && processed?.jpeg?.prefix(2) == Data([0xFF, 0xD8]),
                  "camera pixel buffer converts to scaled CGImage + JPEG",
                  "image=\(processed.map { "\($0.image.width)x\($0.image.height)" } ?? "nil") jpeg=\(processed?.jpeg?.count ?? 0)")
        } else {
            check(false, "camera pixel buffer fixture created", "status=\(pbStatus)")
        }
        guard let frameJPEG = ScreenCaptureService.jpegData(from: src, quality: 0.6) else {
            check(false, "camera fixture JPEG created")
            return
        }

        // ---- privacy switch: off by default, round-trips, older settings decode off ----
        let fresh = AppSettings()
        check(fresh.cameraOnDemand == nil && !fresh.allowsCameraSnapshots,
              "camera snapshot privacy switch defaults to off")
        var optedIn = AppSettings()
        optedIn.cameraOnDemand = true
        if let data = try? JSONEncoder().encode(optedIn),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            check(decoded.allowsCameraSnapshots, "camera snapshot privacy switch round-trips through settings JSON")
        } else {
            check(false, "camera snapshot privacy switch round-trips through settings JSON")
        }
        if let data = try? JSONEncoder().encode(AppSettings()),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj.removeValue(forKey: "cameraOnDemand")
            if let old = try? JSONSerialization.data(withJSONObject: obj),
               let decoded = try? JSONDecoder().decode(AppSettings.self, from: old) {
                check(!decoded.allowsCameraSnapshots, "older settings without the camera switch decode as off")
            } else {
                check(false, "older settings without the camera switch decode as off")
            }
        } else {
            check(false, "older settings encode for the privacy-switch decode check")
        }

        // ---- one-shot snapshot (testMode: no real camera hardware touched) ----
        let c = CameraManager()
        c.testMode = true
        c.testSnapshotJPEG = frameJPEG
        check(c.state == .idle && !c.isBusy, "simulated snapshotter is idle before capture")
        var outcome: CameraSnapshotOutcome?
        Task { @MainActor in outcome = await c.captureSnapshot(waitingUpTo: 0.2) }
        let gotSnapshot = runUntil(timeout: 2) { outcome != nil }
        check(gotSnapshot && outcome == .snapshot(jpeg: frameJPEG) && outcome?.jpeg == frameJPEG,
              "one snapshot call returns exactly one still frame",
              "outcome=\(String(describing: outcome))")
        check(c.state == .idle && !c.isBusy && c.lastProblem == nil,
              "snapshotter returns to idle (camera released) right after the still")

        // missing frame → failed cleanly, camera stays idle
        c.testSnapshotJPEG = nil
        outcome = nil
        Task { @MainActor in outcome = await c.captureSnapshot(waitingUpTo: 0.2) }
        let gotFailure = runUntil(timeout: 2) { outcome != nil }
        if case .failed(let message)? = outcome {
            check(gotFailure && c.state == .failed(message) && c.lastProblem == message && !c.isBusy,
                  "snapshot without a frame fails cleanly and stays idle")
        } else {
            check(false, "snapshot without a frame fails cleanly and stays idle", "outcome=\(String(describing: outcome))")
        }
        c.testSnapshotJPEG = frameJPEG

        // denied authorization → .denied, nothing captured
        c.testAuthStatus = .denied
        outcome = nil
        Task { @MainActor in outcome = await c.captureSnapshot(waitingUpTo: 0.2) }
        let gotDenied = runUntil(timeout: 2) { outcome != nil }
        check(gotDenied && outcome == .denied && c.state == .denied && c.lastProblem == CameraManager.deniedText,
              "denied camera permission returns .denied without capturing")
        c.clearProblem()
        check(c.state == .idle && c.lastProblem == nil, "clearProblem resets the denied badge")
        c.testAuthStatus = .authorized
        c.cancel()
        check(c.state == .idle, "cancel is a harmless no-op while idle")
        c.shutdownSynchronously()
        check(c.state == .idle, "shutdown releases synchronously and stays idle")

        // ---- camera intent detection (natural language) ----
        Loc.apply(.zh)
        check(CameraIntent.detect("我手里拿的是什么") == .open
              && CameraIntent.detect("看一下我现在手里拿的是什么") == .open
              && CameraIntent.detect("打开摄像头看看我手里拿的是什么") == .open
              && CameraIntent.detect("用摄像头看一下现场环境") == .open
              && CameraIntent.detect("帮我关闭摄像头") == .close
              && CameraIntent.detect("不要打开摄像头") == .none
              && CameraIntent.detect("我手里拿的是什么，不要拍照") == .none
              && CameraIntent.detect("把屏幕上的文字总结一下") == .none,
              "Chinese camera intent: physical-view questions / open / close / negation / unrelated")
        Loc.apply(.en)
        check(CameraIntent.detect("What am I holding?") == .open
              && CameraIntent.detect("Open the camera and look at what I am holding") == .open
              && CameraIntent.detect("turn off the camera now") == .close
              && CameraIntent.detect("do not open the camera") == .none
              && CameraIntent.detect("summarize this page") == .none,
              "English camera intent: open / close / negation / unrelated")

        // ---- camera prompts (localized, answer-only, with question) ----
        Loc.apply(.zh)
        let zhSys = PromptBuilder.cameraSystem()
        let zhQ = PromptBuilder.cameraUserText(question: "我手里拿的是什么？")
        let zhEmpty = PromptBuilder.cameraUserText(question: "")
        check(zhSys.contains("通过摄像头") && zhSys.contains("不要输出任何电脑操作命令")
              && zhQ.contains("我手里拿的是什么？") && zhQ.contains("不是电脑屏幕截图")
              && zhEmpty.contains("请看看"),
              "zh camera prompts describe snapshot-only answering and carry the question")
        Loc.apply(.en)
        let enSys = PromptBuilder.cameraSystem()
        let enQ = PromptBuilder.cameraUserText(question: "What am I holding?")
        let enEmpty = PromptBuilder.cameraUserText(question: "")
        check(enSys.contains("looking through the user's camera") && enSys.contains("never any desktop-control commands")
              && enQ.contains("What am I holding?") && enEmpty.contains("Please look"),
              "en camera prompts describe snapshot-only answering and carry the question")
        Loc.apply(.zh)

        // ---- permission kind + diagnostics ----
        check(PermissionKind.camera.settingsAnchor == "Privacy_Camera"
              && !PermissionKind.camera.needsFreshProcess
              && !PermissionKind.camera.canRevealInFinder
              && PermissionKind.camera.guideSteps.count >= 3
              && PermissionKind.camera.whereLine.contains("摄像头")
              && PermissionKind.camera.guideTitle.contains("摄像头"),
              "camera permission kind routes to the Camera pane with guided steps")
        let (diagLog, diagDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: diagDir) }
        let diag = Diagnostics.build(settings: AppSettings(), permissions: PermissionSnapshot(camera: true),
                                     audit: diagLog, localVoiceInstalled: false, secrets: [])
        check(diag.contains("camera: true"), "diagnostics includes optional camera permission state only")
        check(!diag.contains("data:image") && !diag.contains("base64,"), "diagnostics never contains camera frame data")
    }

    /// Full AppModel snapshot flow against the mock LLM: the privacy switch
    /// (off by default, Private mode wins), one-shot capture with the still
    /// attached as image input, no "model doesn't support vision/camera" wall
    /// (works even when the model is flagged non-vision), denied/failed
    /// capture handling, close request, switch-off and data wipe.
    private static func testCameraAnalysis(url: String) {
        print("[camera app flow]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let suiteName = "fledge.selftest.camera.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            check(false, "isolated defaults suite created for camera flow")
            return
        }
        let savedDefaults = SettingsStore.defaults
        SettingsStore.defaults = ud
        let savedLookup = KeychainStore.lookupOverride
        KeychainStore.lookupOverride = { account in
            account == KeychainStore.account(for: "custom") ? "test-key" : ""
        }
        defer {
            KeychainStore.lookupOverride = savedLookup
            SettingsStore.flush()
            SettingsStore.defaults = savedDefaults
            ud.removePersistentDomain(forName: suiteName)
            Loc.apply(.zh)
        }

        let model = AppModel()
        let (auditLog, auditDir) = tempAudit()
        defer {
            auditLog.flush()
            try? FileManager.default.removeItem(at: auditDir)
        }
        model.engine.audit = auditLog
        model.camera.testMode = true

        guard let frame = makeTestCGImage(width: 64, height: 48),
              let frameJPEG = ScreenCaptureService.jpegData(from: frame, quality: 0.6) else {
            check(false, "camera flow fixture frame created")
            return
        }
        model.camera.testSnapshotJPEG = frameJPEG

        check(model.camera.state == .idle && !model.cameraBusy && !model.settings.allowsCameraSnapshots,
              "AppModel starts with the camera idle and the snapshot privacy switch off")

        var s = model.settings
        s.language = .zh
        s.providerId = "custom"
        s.modelId = "mock-model"
        // A model flagged non-vision must still work: the snapshot is sent as
        // image input like a screenshot and there is no pre-emptive vision gate.
        s.customVision = false
        s.baseURLOverrides["custom"] = url
        s.mode = .dryRun
        s.captureVision = false
        s.privateMode = false
        s.cameraOnDemand = false
        s.saveHistory = true
        s.speakReplies = false
        model.settings = s

        // ---- switch off: asking never touches the camera, just explains where to enable it ----
        model.ask("我手里拿的是什么")
        check(!model.isRunning && model.camera.state == .idle && !model.cameraBusy
              && model.answer.contains("按需拍摄摄像头画面") && model.answer.contains("设置 › 隐私"),
              "snapshot privacy switch off explains where to enable it without touching the camera",
              "answer=\(model.answer.prefix(40)) state=\(model.camera.state)")
        check(model.sessions.isEmpty,
              "blocked snapshot request is not written to history")
        check(model.cameraSwitchOffNotice && model.answer.contains("去隐私设置"),
              "switch-off guidance offers a one-click jump to Fledge's own Privacy settings")
        model.requestSettingsPane(.privacy)
        check(model.settingsPaneRequest == .privacy,
              "camera guidance requests the Privacy pane of Fledge Settings")
        let paneConsumed = model.consumeSettingsPaneRequest()
        check(paneConsumed == .privacy && model.settingsPaneRequest == nil,
              "the Settings pane request is consumed once")

        // ---- turning the switch on allows snapshots; the camera stays idle ----
        model.setCameraSnapshotsAllowed(true)
        check(model.settings.allowsCameraSnapshots && model.camera.state == .idle && !model.cameraBusy,
              "privacy switch on allows snapshots while the camera stays idle")
        check(!model.cameraSwitchOffNotice && model.cameraNotice == nil,
              "turning the privacy switch on clears the jump-to-Privacy notice")

        // ---- Private mode refuses even with the switch on ----
        var priv = model.settings
        priv.privateMode = true
        model.settings = priv
        model.ask("我手里拿的是什么")
        check(!model.isRunning && model.camera.state == .idle
              && model.answer.contains("隐私模式") && model.cameraNotice?.contains("隐私模式") == true,
              "Private mode refuses a snapshot even when the switch is on",
              "answer=\(model.answer.prefix(30)) state=\(model.camera.state)")
        var privOff = model.settings
        privOff.privateMode = false
        model.settings = privOff
        model.cameraNotice = nil

        // ---- explicit question → one still → image input → answer from it ----
        let before = model.sessions.count
        model.ask("我手里拿的是什么")
        let answered = runUntil(timeout: 20) {
            !model.isRunning && !model.answer.isEmpty && model.sessions.count == before + 1
        }
        check(answered && model.answer.contains("白色杯子") && !model.answer.contains("没有收到摄像头画面"),
              "explicit question captures one snapshot and answers from the attached image",
              "answer=\(model.answer.debugDescription) sessions=\(model.sessions.count)")
        check(!model.answer.contains("不支持视觉") && !model.answer.contains("不支持摄像头")
              && (model.lastError ?? "").isEmpty,
              "no 'model doesn't support vision/camera' message is produced",
              "error=\(model.lastError ?? "nil")")
        check(model.camera.state == .idle && !model.cameraBusy && !model.camera.isCapturing,
              "camera is released (idle) as soon as the still is captured",
              "state=\(model.camera.state)")
        check(model.steps.isEmpty && model.runState != .failed,
              "snapshot analysis never executes computer actions", "steps=\(model.steps.count) state=\(model.runState)")
        let record = model.sessions.first
        check(record?.mode == .guide && record?.answer.contains("白色杯子") == true && record?.steps.isEmpty == true,
              "snapshot answer is saved as a text-only guide record")
        check((record?.rawModelOutput ?? "").contains("白色杯子"), "snapshot raw model output is stored as text")
        if let data = try? JSONEncoder().encode(model.sessions) {
            let json = String(data: data, encoding: .utf8) ?? ""
            check(!json.contains("data:image") && !json.contains("/9j/"),
                  "history contains no snapshot image data", "json=\(json.count) chars")
        } else {
            check(false, "history encodes to JSON")
        }

        // ---- another natural phrasing routes to the same snapshot flow ----
        let before2 = model.sessions.count
        model.ask("看一下我现在手里拿的是什么")
        let answered2 = runUntil(timeout: 20) {
            !model.isRunning && model.sessions.count == before2 + 1
        }
        check(answered2 && model.answer.contains("白色杯子") && model.camera.state == .idle,
              "natural phrasing about what's in hand captures and answers the same way",
              "answer=\(model.answer.debugDescription) state=\(model.camera.state)")

        // ---- permission denied → guidance, no capture, no image sent ----
        model.camera.testAuthStatus = .denied
        let beforeDenied = model.sessions.count
        model.ask("我手里拿的是什么")
        let deniedDone = runUntil(timeout: 5) { !model.isRunning && model.sessions.count == beforeDenied + 1 }
        check(deniedDone && model.answer.contains("摄像头") && model.answer.contains("系统设置")
              && model.camera.state == .denied && model.cameraNotice != nil,
              "denied camera permission explains how to allow it and sends no image",
              "answer=\(model.answer.prefix(30)) state=\(model.camera.state)")
        model.camera.testAuthStatus = .authorized
        model.camera.clearProblem()
        model.cameraNotice = nil

        // ---- capture failure → clear error, camera returns to idle ----
        model.camera.testSnapshotJPEG = nil
        let beforeFail = model.sessions.count
        model.ask("我手里拿的是什么")
        let failDone = runUntil(timeout: 10) { !model.isRunning && model.sessions.count == beforeFail + 1 }
        check(failDone && model.runState == .failed && (model.lastError ?? "").isEmpty == false
              && model.camera.state == .failed(model.lastError ?? "") && !model.cameraBusy,
              "failed snapshot reports the reason and leaves the camera idle",
              "state=\(model.camera.state) error=\(model.lastError ?? "nil")")
        model.camera.testSnapshotJPEG = frameJPEG
        model.camera.clearProblem()
        model.cameraNotice = nil

        // ---- "关闭摄像头" only explains/cancels; there is no persistent session ----
        model.ask("关闭摄像头")
        check(!model.isRunning && model.camera.state == .idle && model.answer.contains("已关闭")
              && model.answer.contains("摄像头") && model.cameraNotice == nil,
              "close request explains the camera is off and released",
              "answer=\(model.answer.prefix(30)) state=\(model.camera.state)")

        // ---- turning the switch off leaves everything idle ----
        model.setCameraSnapshotsAllowed(false)
        check(!model.settings.allowsCameraSnapshots && model.camera.state == .idle && !model.cameraBusy,
              "turning the privacy switch off leaves the camera idle")

        // ---- wipeAllData resets the switch and leaves the camera idle ----
        model.setCameraSnapshotsAllowed(true)
        model.wipeAllData()
        let wipedIdle = runUntil(timeout: 2) { model.camera.state == .idle && !model.cameraBusy }
        check(wipedIdle && !model.settings.allowsCameraSnapshots && model.cameraNotice == nil,
              "wiping all data resets the snapshot switch and leaves the camera idle",
              "state=\(model.camera.state) allows=\(model.settings.allowsCameraSnapshots)")

        model.shutdownCamera()
        check(model.camera.state == .idle && !model.cameraBusy,
              "shutdownCamera releases synchronously and stays idle")
        Loc.apply(.zh)
    }

    // MARK: Unified API entry & model discovery

    private static func testModelAPIDiscovery(url: String) {
        print("[model api]")
        let savedLang = Loc.lang
        Loc.lang = .zh
        defer { Loc.lang = savedLang }

        // 1. Provider recognition from the endpoint host.
        let ds = ProviderCatalog.detectAPIProvider("https://api.deepseek.com/v1")
        let qwen = ProviderCatalog.detectAPIProvider("https://dashscope.aliyuncs.com/compatible-mode/v1")
        let kimi = ProviderCatalog.detectAPIProvider("https://api.moonshot.cn/v1")
        let glm = ProviderCatalog.detectAPIProvider("https://open.bigmodel.cn/api/paas/v4")
        let sf = ProviderCatalog.detectAPIProvider("https://api.siliconflow.cn/v1")
        let ark = ProviderCatalog.detectAPIProvider("https://ark.cn-beijing.volces.com/api/v3")
        let ollama = ProviderCatalog.detectAPIProvider("http://127.0.0.1:11434/v1")
        let unknown = ProviderCatalog.detectAPIProvider("https://gateway.example.test/v1")
        let invalid = ProviderCatalog.detectAPIProvider("not a url")
        check(ds?.id == "deepseek" && qwen?.id == "qwen" && kimi?.id == "kimi" && glm?.id == "glm"
              && sf?.id == "siliconflow" && ark?.id == "ark" && ollama?.id == "ollama",
              "endpoint host detects every built-in domestic provider + local Ollama",
              "ds=\(ds?.id ?? "nil") qwen=\(qwen?.id ?? "nil") kimi=\(kimi?.id ?? "nil") glm=\(glm?.id ?? "nil") sf=\(sf?.id ?? "nil") ark=\(ark?.id ?? "nil") ollama=\(ollama?.id ?? "nil")")
        check(unknown == nil && invalid == nil, "unknown / invalid endpoints fall back to the custom provider")

        // 2. Models endpoint normalization and response parsing.
        let epOK = LLMClient.modelsEndpoint("https://api.deepseek.com/v1")?.absoluteString == "https://api.deepseek.com/v1/models"
            && LLMClient.modelsEndpoint("https://api.deepseek.com/v1/")?.absoluteString == "https://api.deepseek.com/v1/models"
            && LLMClient.modelsEndpoint("https://api.deepseek.com/v1/chat/completions")?.absoluteString == "https://api.deepseek.com/v1/models"
            && LLMClient.modelsEndpoint("https://x.test/v1/models")?.absoluteString == "https://x.test/v1/models"
        check(epOK, "models endpoint joins base URLs, trailing slashes, chat URLs and /models URLs")
        let parsedData = (try? LLMClient.parseModelIDs(Data(#"{"data":[{"id":"a"},{"id":"b"}]}"#.utf8))) ?? []
        let parsedModels = (try? LLMClient.parseModelIDs(Data(#"{"models":["c",{"id":"d"}]}"#.utf8))) ?? []
        let parsedArray = (try? LLMClient.parseModelIDs(Data(#"["e"]"#.utf8))) ?? []
        var invalidThrown = false
        do { _ = try LLMClient.parseModelIDs(Data(#"{"unexpected":true}"#.utf8)) } catch { invalidThrown = true }
        check(parsedData == ["a", "b"] && parsedModels == ["c", "d"] && parsedArray == ["e"] && invalidThrown,
              "model list parser accepts data/models/array shapes and rejects unknown shapes",
              "data=\(parsedData) models=\(parsedModels) array=\(parsedArray) invalid=\(invalidThrown)")

        // 3. Aggregation: trim, filter non-chat, merge duplicates, catalog metadata, vision heuristic.
        let agg = ModelCatalog.aggregate(rawIDs: [
            "deepseek-chat", " deepseek-chat ", "DeepSeek-Chat", "deepseek-reasoner",
            "text-embedding-3-small", "some-vision-vl", ""
        ])
        let ids = agg.models.map { $0.id }
        check(ids.count == 3 && Set(ids.map { $0.lowercased() }).count == 3,
              "aggregate merges duplicate model IDs case-insensitively",
              "ids=\(ids)")
        check(agg.duplicates == 2 && agg.filtered == 1,
              "aggregate reports duplicate + filtered counts",
              "dups=\(agg.duplicates) filtered=\(agg.filtered)")
        check(agg.models.first(where: { $0.id == "deepseek-chat" })?.name == "DeepSeek 对话"
              && agg.models.first(where: { $0.id == "deepseek-chat" })?.vision == false,
              "aggregate enriches known models with catalog metadata")
        check(agg.models.first(where: { $0.id == "some-vision-vl" })?.vision == true
              && agg.models.first(where: { $0.id == "deepseek-reasoner" })?.vision == false,
              "aggregate guesses vision support for unknown models")
        let customAgg = ModelCatalog.aggregate(rawIDs: ["unknown-model"])
        check(customAgg.models.count == 1 && customAgg.models[0].name == "unknown-model" && !customAgg.models[0].vision,
              "aggregate falls back to the raw ID for unknown models")

        // 4. Direct GET /models against the mock (success + HTTP error).
        var listIDs: [String] = []
        var badStatus: Int?
        var listDone = false
        Task { @MainActor in
            do {
                listIDs = try await LLMClient().listModels(baseURL: url, apiKey: "test-key")
                do {
                    _ = try await LLMClient().listModels(baseURL: url, apiKey: "bad-key")
                } catch let e as LLMError {
                    if case .http(let status, _) = e { badStatus = status }
                }
            } catch {
                listIDs = ["error:\(error.localizedDescription)"]
            }
            listDone = true
        }
        check(runUntil(timeout: 8) { listDone }, "GET /models request completes")
        check(listIDs == ["deepseek-chat", "deepseek-reasoner"], "GET /models returns the mock model list", "ids=\(listIDs)")
        check(badStatus == 401, "GET /models surfaces HTTP 401 for an invalid key", "status=\(String(describing: badStatus))")

        // 5. AppModel: unified API apply, demo round-trip, discovery states.
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }
        let suiteName = "fledge.selftest.discovery.\(UUID().uuidString)"
        guard let ud = UserDefaults(suiteName: suiteName) else {
            check(false, "isolated defaults suite created for model discovery")
            return
        }
        let savedDefaults = SettingsStore.defaults
        SettingsStore.defaults = ud
        var currentKey = "test-key"
        let savedLookup = KeychainStore.lookupOverride
        KeychainStore.lookupOverride = { account in
            account == KeychainStore.account(for: "custom") ? currentKey : ""
        }
        defer {
            KeychainStore.lookupOverride = savedLookup
            SettingsStore.flush()
            SettingsStore.defaults = savedDefaults
            ud.removePersistentDomain(forName: suiteName)
        }
        let model = AppModel()
        let end = { (endpoint: String, key: String, discover: Bool) -> Bool in
            model.applyUnifiedAPI(endpoint: endpoint, key: key, discover: discover)
        }
        check(end("https://dashscope.aliyuncs.com/compatible-mode/v1", "", false)
              && model.settings.providerId == "qwen" && model.settings.modelId == "qwen-vl-max"
              && model.apiProvider.id == "qwen" && model.effectiveVision(for: model.currentProvider, modelId: model.settings.modelId),
              "unified entry switches to the detected provider with its default model",
              "provider=\(model.settings.providerId) model=\(model.settings.modelId)")
        check(!end("not a url", "", false) && model.settings.providerId == "qwen",
              "unified entry rejects an invalid endpoint without changing the selection")
        check(end(ProviderCatalog.deepseek.baseURL, "", false)
              && model.settings.providerId == "deepseek" && model.settings.modelId == "deepseek-chat"
              && model.unifiedEndpoint == ProviderCatalog.deepseek.baseURL,
              "switching back to the DeepSeek endpoint restores its default model + endpoint")
        model.useDemoModel()
        let demoKept = model.currentProvider.isDemo && model.apiProvider.id == "deepseek"
            && model.settings.modelId == ProviderCatalog.demo.defaultModel
        model.leaveDemoModel()
        check(demoKept && model.currentProvider.id == "deepseek" && model.settings.modelId == "deepseek-chat",
              "offline demo remembers and restores the last API provider + model",
              "provider=\(model.settings.providerId) model=\(model.settings.modelId)")

        // Point the unified entry at the local mock as a custom endpoint.
        var s = model.settings
        s.providerId = "custom"
        s.modelId = "old-model"
        s.baseURLOverrides["custom"] = url
        s.customVision = false
        s.saveHistory = false
        model.settings = s
        model.resetModelDiscovery()
        model.discoverModels(manual: true)
        let foundDefault = runUntil(timeout: 6) {
            if case .found = model.modelDiscovery { return true }
            return false
        }
        var defaultInfo = ""
        if case .found(let list, let d, let f) = model.modelDiscovery {
            defaultInfo = "count=\(list.count) dups=\(d) filtered=\(f) selected=\(model.settings.modelId)"
        } else {
            defaultInfo = "state=\(model.modelDiscovery)"
        }
        let resolved = model.resolveModel()
        check(foundDefault && model.modelPickerOptions.map { $0.id } == ["deepseek-chat", "deepseek-reasoner"],
              "discovery fills the single dropdown with detected models", defaultInfo)
        check(foundDefault && model.settings.modelId == "deepseek-chat",
              "discovery auto-selects an available model when the old one is not returned", defaultInfo)
        check(resolved.provider.id == "custom" && resolved.modelId == "deepseek-chat"
              && resolved.baseURL == url && resolved.apiKey == "test-key" && !resolved.isDemo,
              "selecting a discovered model keeps the existing resolveModel call flow",
              "provider=\(resolved.provider.id) model=\(resolved.modelId) base=\(resolved.baseURL) key=\(resolved.apiKey)")

        currentKey = "test-dup-models"
        model.discoverModels(manual: true)
        let foundDup = runUntil(timeout: 6) {
            if case .found(_, let d, _) = model.modelDiscovery { return d > 0 }
            return false
        }
        var dupInfo = ""
        var dupIDs: [String] = []
        if case .found(let list, let d, let f) = model.modelDiscovery {
            dupIDs = list.map { $0.id }
            dupInfo = "ids=\(dupIDs) dups=\(d) filtered=\(f)"
        } else {
            dupInfo = "state=\(model.modelDiscovery)"
        }
        check(foundDup && dupIDs == ["deepseek-chat", "deepseek-reasoner", "some-vision-vl"],
              "duplicate API models merge into one dropdown entry", dupInfo)
        if case .found(_, let d, let f) = model.modelDiscovery {
            check(d == 2 && f == 1, "duplicate merge + non-chat filtering counts are reported", dupInfo)
        } else {
            check(false, "duplicate merge + non-chat filtering counts are reported", dupInfo)
        }
        model.setModelId("some-vision-vl")
        let visionResolved = model.resolveModel()
        check(visionResolved.modelId == "some-vision-vl" && visionResolved.vision && visionResolved.baseURL == url,
              "a discovered vision model is passed into the existing request flow",
              "model=\(visionResolved.modelId) vision=\(visionResolved.vision)")

        currentKey = "test-empty-models"
        model.discoverModels(manual: true)
        let gotEmpty = runUntil(timeout: 6) {
            if case .empty = model.modelDiscovery { return true }
            return false
        }
        var emptyInfo = "state=\(model.modelDiscovery)"
        if case .empty(let f) = model.modelDiscovery { emptyInfo = "filtered=\(f)" }
        check(gotEmpty, "an API returning no models reports the empty state", emptyInfo)
        check(model.settings.modelId == "some-vision-vl"
              && model.modelPickerOptions.contains(where: { $0.id == "some-vision-vl" }),
              "no available models keeps the previous selection visible in the fallback dropdown",
              "model=\(model.settings.modelId) options=\(model.modelPickerOptions.map { $0.id })")

        currentKey = "bad-key"
        model.discoverModels(manual: true)
        let gotFail = runUntil(timeout: 6) {
            if case .failed = model.modelDiscovery { return true }
            return false
        }
        var failMsg = ""
        if case .failed(let m) = model.modelDiscovery { failMsg = m }
        check(gotFail && failMsg.contains("API Key") && failMsg.contains("401"),
              "an invalid API key reports a clear discovery error", failMsg)
        check(model.settings.modelId == "some-vision-vl",
              "discovery failure keeps the current model selected", model.settings.modelId)

        currentKey = "invalid-models"
        model.discoverModels(manual: true)
        let gotInvalid = runUntil(timeout: 6) {
            if case .failed(let m) = model.modelDiscovery { return m.contains("模型列表") }
            return false
        }
        check(gotInvalid, "an endpoint without a recognizable model list reports a clear error",
              "state=\(model.modelDiscovery)")

        currentKey = ""
        // No-key validation is checked against a remote provider (local
        // endpoints such as the mock are allowed to run without a key).
        _ = model.applyUnifiedAPI(endpoint: ProviderCatalog.deepseek.baseURL, key: "", discover: false)
        model.discoverModels(manual: true)
        var noKeyMsg = ""
        if case .failed(let m) = model.modelDiscovery { noKeyMsg = m }
        check(model.settings.providerId == "deepseek" && noKeyMsg.contains("API Key"),
              "manual detection without a key explains what is missing", noKeyMsg)
        model.resetModelDiscovery()
        model.discoverModels(manual: false)
        check(model.modelDiscovery == .idle, "silent auto-detection stays idle when no key is stored yet",
              "state=\(model.modelDiscovery)")
        Loc.lang = savedLang
    }

    private static func makeTestResolved() -> ResolvedModel {
        ResolvedModel(provider: ProviderCatalog.custom, modelId: "mock-model", modelName: "Mock", baseURL: "http://127.0.0.1:18089/v1", apiKey: "test-key", vision: false, isDemo: false)
    }

    // MARK: Mock LLM

    private static func testMock(url: String) {
        print("[mock llm]")
        var streamed = ""
        var done = false
        var errorText: String?
        var pong: String?

        Task { @MainActor in
            do {
                let cfg = LLMClient.Config(baseURL: url, apiKey: "test-key", model: "mock-model", temperature: 0, maxTokens: 200)
                for try await delta in LLMClient().stream(messages: [ChatTurn(role: "user", text: "你好", imageDataURL: nil)], config: cfg) {
                    streamed += delta
                }
                pong = try await LLMClient().ping(config: cfg)
            } catch {
                errorText = error.localizedDescription
            }
            done = true
        }
        let finished = runUntil(timeout: 12) { done }
        check(finished, "stream finished")
        if let errorText { check(false, "stream error", errorText) }
        check(streamed.contains("click"), "streamed deltas parsed", "got \(streamed.debugDescription)")
        check(pong?.contains("连接") == true, "ping reply parsed", "got \(pong ?? "nil")")
    }

    // MARK: Engine loop against mock

    private static func testEngine(url: String) {
        print("[engine]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var stepCount = 0
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        engine.onEvent = { event in
            switch event {
            case .step: stepCount += 1
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: false,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        let req = EngineRequest(prompt: "测试任务", resolved: resolved, mode: .dryRun, settings: settings, screenshotData: nil, screenSummary: "前台应用：Finder")
        engine.run(req)

        let done = runUntil(timeout: 12) { finishedOutcome != nil }
        check(done, "engine finished")
        if let errorText { check(false, "engine error", errorText) }
        check(stepCount >= 1, "engine executed streamed commands", "steps=\(stepCount)")
        check(!answer.isEmpty, "engine captured answer", "answer=\(answer.debugDescription)")
        check(finishedOutcome == .done, "engine outcome", "got \(String(describing: finishedOutcome))")
        check(engine.rawOutput.contains("搜索框") && engine.rawOutput.contains("演示结束"),
              "engine exposes raw model output", engine.rawOutput.prefix(80).description)
        let auditText = auditLog.recentText()
        let entries = auditText.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(AuditEntry.self, from: Data($0.utf8))
        }
        check(!entries.isEmpty
              && entries.allSatisfy { !$0.ts.isEmpty && $0.mode == "dryRun" && !$0.kind.isEmpty
                  && !$0.decision.isEmpty && !$0.result.isEmpty && $0.elapsedMs >= 0 }
              && entries.contains(where: { $0.kind == "click" && $0.decision == "allow" }),
              "engine writes audit entries with decision, reason, elapsed and result",
              "entries=\(entries.count)")
    }

    /// A model response that performs an action without finishing must trigger a
    /// follow-up round carrying the execution results and the fresh observation.
    private static func testEngineMultiRound(url: String) {
        print("[multi-round engine]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var stepCount = 0
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        engine.onEvent = { event in
            switch event {
            case .step: stepCount += 1
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: false,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 6
        let req = EngineRequest(prompt: "多轮任务", resolved: resolved, mode: .dryRun, settings: settings, screenshotData: nil, screenSummary: "前台应用：Finder")
        engine.run(req)

        let done = runUntil(timeout: 15) { finishedOutcome != nil }
        check(done, "multi-round engine finished")
        if let errorText { check(false, "multi-round engine error", errorText) }
        check(stepCount >= 1, "first round executed an action", "steps=\(stepCount)")
        check(answer.contains("第二轮"), "engine sent observations back for a second round", "answer=\(answer.debugDescription)")
        check(!answer.contains("观察上下文不完整"), "observation carried every required field", "answer=\(answer.debugDescription)")
        check(answer.contains("多轮完成"), "second round answer captured", "answer=\(answer.debugDescription)")
        check(stepCount == 1, "second round did not re-run the first step", "steps=\(stepCount)")
        check(finishedOutcome == .done, "multi-round outcome", "got \(String(describing: finishedOutcome))")
    }

    /// A failed step must be fed back with its detail and an explicit
    /// "change strategy" hint; the mock only returns the retry script when
    /// that feedback arrived.
    private static func testEngineFailureFeedback(url: String) {
        print("[failure feedback]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var stepCount = 0
        var failedSteps: [StepRecord] = []
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        engine.onEvent = { event in
            switch event {
            case .step: stepCount += 1
            case .stepUpdated(let s): if s.status == .failed { failedSteps.append(s) }
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: false,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 6
        let req = EngineRequest(prompt: "失败重试任务", resolved: resolved, mode: .dryRun, settings: settings, screenshotData: nil, screenSummary: "前台应用：Finder")
        engine.run(req)

        let done = runUntil(timeout: 15) { finishedOutcome != nil }
        check(done, "failure-feedback engine finished")
        if let errorText { check(false, "failure-feedback engine error", errorText) }
        check(failedSteps.count == 1 && !failedSteps[0].detail.isEmpty,
              "first round recorded a failed step with detail",
              "failed=\(failedSteps.map { $0.detail })")
        check(answer.contains("第二轮：已收到失败并更换策略") && !answer.contains("未收到失败反馈"),
              "engine fed the failure back to the model", "answer=\(answer.debugDescription)")
        check(answer.contains("失败重试完成") && !answer.contains("缺少失败反馈"),
              "model changed strategy after failure", "answer=\(answer.debugDescription)")
        check(stepCount == 1, "failed round did not execute further commands", "steps=\(stepCount)")
        check(finishedOutcome == .done, "failure-feedback outcome", "got \(String(describing: finishedOutcome))")
    }

    /// Two rounds with no parseable command must stop the loop (after one
    /// nudge) without sending a third request to the model.
    private static func testEngineIdleStop(url: String) {
        print("[idle rounds]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var stepCount = 0
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        engine.onEvent = { event in
            switch event {
            case .step: stepCount += 1
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: false,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 6
        let req = EngineRequest(prompt: "空转任务", resolved: resolved, mode: .dryRun, settings: settings, screenshotData: nil, screenSummary: "前台应用：Finder")
        engine.run(req)

        let done = runUntil(timeout: 15) { finishedOutcome != nil }
        check(done, "idle-round engine stopped")
        if let errorText { check(false, "idle-round engine error", errorText) }
        check(stepCount == 0, "no commands were executed", "steps=\(stepCount)")
        let stoppedMessage = answer.contains("连续两轮") || answer.contains("two rounds in a row")
        check(stoppedMessage, "engine reported the empty-round stop", "answer=\(answer.debugDescription)")
        check(!answer.contains("第三轮不应到达") && !answer.contains("空转未停止"),
              "no request was sent after two empty rounds", "answer=\(answer.debugDescription)")
        check(finishedOutcome == .done, "idle-round outcome", "got \(String(describing: finishedOutcome))")
    }

    /// Multi-round vision task: every request carries at most one image (the
    /// newest screenshot), never the base64 of earlier rounds, and token
    /// estimates are reported for each request.
    private static func testEngineImageBudget(url: String) {
        print("[image budget]")
        var jpeg: Data? = nil
        if let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let img = ctx.makeImage() {
            jpeg = ScreenCaptureService.jpegData(from: img, quality: 0.6)
        }
        guard let shot = jpeg else {
            check(false, "image-budget test generated a JPEG")
            return
        }
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        var tokenEvents: [Int] = []
        engine.onEvent = { event in
            switch event {
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            case .tokens(let n): tokenEvents.append(n)
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: true,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 6
        settings.captureVision = true
        settings.privateMode = false
        var req = EngineRequest(prompt: "图片任务", resolved: resolved, mode: .dryRun, settings: settings,
                                screenshotData: nil, screenSummary: "主屏幕：1512 × 982 点")
        req.screenshotData = shot
        req.screenshotProvider = { shot }
        engine.run(req)

        let done = runUntil(timeout: 20) { finishedOutcome != nil }
        check(done, "image-budget engine finished")
        if let errorText { check(false, "image-budget engine error", errorText) }
        check(answer.contains("多轮单图完成") && !answer.contains("截图数量异常") && !answer.contains("缺少截图"),
              "round 2 request carried exactly one screenshot (the newest)", "answer=\(answer.debugDescription)")
        check(tokenEvents.count >= 2, "token estimates emitted for every request", "events=\(tokenEvents)")
        check(tokenEvents.allSatisfy { $0 > 0 } && engine.lastEstimatedTokens == tokenEvents.last,
              "token estimate events are positive and match lastEstimatedTokens", "events=\(tokenEvents)")
        check(finishedOutcome == .done, "image-budget outcome", "got \(String(describing: finishedOutcome))")
    }

    /// AX summary reaches the model in normal mode; Private mode neither calls
    /// the AX provider nor attaches a screenshot.
    private static func testEngineAXContext(url: String) {
        print("[engine context]")
        OverlayCenter.disabled = true
        defer { OverlayCenter.disabled = false }

        // ---- normal mode: interactive element summary is sent ----
        let engine = AgentEngine()
        let (auditLog, auditDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: auditDir) }
        engine.audit = auditLog
        var answer = ""
        var finishedOutcome: TaskOutcome?
        var errorText: String?
        var tokenEvents: [Int] = []
        var axCalls = 0
        engine.onEvent = { event in
            switch event {
            case .answer(let a): answer = a
            case .finished(let o): finishedOutcome = o
            case .error(let e): errorText = e
            case .tokens(let n): tokenEvents.append(n)
            default: break
            }
        }
        let resolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: false,
            isDemo: false
        )
        var settings = AppSettings()
        settings.confirmRisky = false
        settings.mode = .dryRun
        settings.maxSteps = 4
        var req = EngineRequest(prompt: "摘要任务", resolved: resolved, mode: .dryRun, settings: settings,
                                screenshotData: nil, screenSummary: "主屏幕：1512 × 982 点")
        req.axSummaryProvider = {
            axCalls += 1
            return "- 按钮「保存草稿」\n- 按钮「发布」"
        }
        engine.run(req)

        let done = runUntil(timeout: 15) { finishedOutcome != nil }
        check(done, "AX-context engine finished")
        if let errorText { check(false, "AX-context engine error", errorText) }
        check(answer.contains("已收到可交互元素摘要") && !answer.contains("缺少可交互元素摘要"),
              "AX summary reached the model", "answer=\(answer.debugDescription)")
        check(axCalls == 1, "AX provider called once for the first round", "calls=\(axCalls)")
        check(tokenEvents.count == 1 && tokenEvents[0] > 0 && engine.lastEstimatedTokens == tokenEvents[0],
              "token estimate emitted for the AX request", "events=\(tokenEvents)")
        check(finishedOutcome == .done, "AX-context outcome", "got \(String(describing: finishedOutcome))")

        // ---- private mode: no AX summary, no screenshot ----
        let pEngine = AgentEngine()
        let (pAudit, pDir) = tempAudit()
        defer { try? FileManager.default.removeItem(at: pDir) }
        pEngine.audit = pAudit
        var pAnswer = ""
        var pOutcome: TaskOutcome?
        var pError: String?
        var pAXCalls = 0
        pEngine.onEvent = { event in
            switch event {
            case .answer(let a): pAnswer = a
            case .finished(let o): pOutcome = o
            case .error(let e): pError = e
            default: break
            }
        }
        var jpeg: Data? = nil
        if let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let img = ctx.makeImage() {
            jpeg = ScreenCaptureService.jpegData(from: img, quality: 0.6)
        }
        let pResolved = ResolvedModel(
            provider: ProviderCatalog.custom,
            modelId: "mock-model",
            modelName: "Mock",
            baseURL: url,
            apiKey: "test-key",
            vision: true,
            isDemo: false
        )
        var pSettings = settings
        pSettings.captureVision = true
        pSettings.privateMode = true
        var pReq = EngineRequest(prompt: "隐私摘要任务", resolved: pResolved, mode: .dryRun, settings: pSettings,
                                 screenshotData: nil, screenSummary: "主屏幕：1512 × 982 点")
        pReq.screenshotData = jpeg
        pReq.screenshotProvider = { jpeg }
        pReq.axSummaryProvider = {
            pAXCalls += 1
            return "- 按钮「保存草稿」"
        }
        pEngine.run(pReq)

        let pDone = runUntil(timeout: 15) { pOutcome != nil }
        check(pDone, "private-mode engine finished")
        if let pError { check(false, "private-mode engine error", pError) }
        check(pAnswer.contains("隐私模式未发送摘要") && !pAnswer.contains("隐私模式泄露摘要"),
              "private mode sends neither AX summary nor screenshot", "answer=\(pAnswer.debugDescription)")
        check(pAXCalls == 0, "private mode never invokes the AX provider", "calls=\(pAXCalls)")
        check(pOutcome == .done, "private-mode outcome", "got \(String(describing: pOutcome))")
    }
}

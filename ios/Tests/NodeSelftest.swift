import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

@main
struct NodeSelftest {
    static func main() {
        var failures: [String] = []
        func check(_ condition: Bool, _ name: String) {
            if !condition { failures.append(name) }
        }

        testHello(check)
        testParse(check)
        testIsFatal(check)
        testCloseReason(check)
        testReadyDeadline(check)
        testLoadingEvent(check)
        testSessionLoadingCallback(check)
        testPreReadyAudioBuffer(check)
        testStartReadyWatchdog(check)
        testExplicitCloseDoesNotNotify(check)
        pcmChecks(sampleRate: 48_000, channels: 2, check: check)
        pcmChecks(sampleRate: 44_100, channels: 1, check: check)
        testCMSampleBufferPaths(check)
        runPCMConverterSelftest(check)
        runPairingSelftest(check)
        runTailnetPinSelftest(check)
        runReconnectSelftest(check)

        if failures.isEmpty {
            print("SELFTEST OK")
        } else {
            for f in failures { print("FAIL: \(f)") }
            exit(1)
        }
    }

    static func testHello(_ check: (Bool, String) -> Void) {
        guard let hello = NodeHello(src: "de", dst: "zh") else {
            check(false, "NodeHello 合法语言码应可构造")
            return
        }
        guard let data = hello.json().data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            check(false, "hello JSON 应可解析")
            return
        }
        check(obj["type"] as? String == "hello", "hello JSON type 字段")
        check((obj["v"] as? NSNumber)?.intValue == 2, "hello JSON v 字段")
        check(obj["src"] as? String == "de", "hello JSON src 字段")
        check(obj["dst"] as? String == "zh", "hello JSON dst 字段")
        check((obj["sample_rate"] as? NSNumber)?.intValue == 16000, "hello JSON sample_rate 字段")
        check(obj["format"] as? String == "s16le", "hello JSON format 字段")

        check(NodeHello(src: "zh-Hans", dst: "de") != nil, "合法 zh-Hans")
        check(NodeHello(src: "eng", dst: "de") != nil, "合法 eng")
        check(NodeHello(src: "de-DE", dst: "zh") != nil, "合法 de-DE")
        check(NodeHello(src: "DE", dst: "zh") == nil, "大写 DE 非法")
        check(NodeHello(src: "deutsch", dst: "zh") == nil, "过长语言码非法")
        check(NodeHello(src: "de", dst: "zh_CN") == nil, "下划线非法")
        check(NodeHello(src: "de", dst: "z") == nil, "单字符非法")
        check(NodeHello(src: "", dst: "zh") == nil, "空串非法")
        check(NodeHello(src: "de", dst: "") == nil, "空目标语言非法")
        check(NodeHello(src: "de\n", dst: "zh") == nil, "HC-B12：src 尾随换行非法")
        check(NodeHello(src: "zh-Hans\n", dst: "de") == nil, "HC-B12：带地区码尾随换行非法")
        check(NodeHello(src: " de", dst: "zh") == nil, "HC-B12：src 首尾空格非法")
        check(NodeHello(src: "de ", dst: "zh") == nil, "HC-B12：src 尾随空格非法")
        check(NodeHello(src: "de\u{0000}", dst: "zh") == nil, "HC-B12：src 控制字符非法")
        check(!NodeEvent.isValidFinalTime(a0: Double.infinity, a1: 1),
              "HC-B12：直接构造的非有限 a0 必须被 isFinite 校验拒绝")
        check(!NodeEvent.isValidFinalTime(a0: 0, a1: Double.infinity),
              "HC-B12：直接构造的非有限 a1 必须被 isFinite 校验拒绝")
    }

    static func testParse(_ check: (Bool, String) -> Void) {
        if case .ready(let cold)? = NodeEvent.parse(#"{"ev":"ready","cold":true}"#) {
            check(cold, "ready cold=true")
        } else { check(false, "ready cold=true 应解析") }
        if case .ready(let cold)? = NodeEvent.parse(#"{"ev":"ready","cold":false}"#) {
            check(!cold, "ready cold=false")
        } else { check(false, "ready cold=false 应解析") }

        if case .final(let id, let a0, let a1, let text)? = NodeEvent.parse(#"{"ev":"final","id":3,"a0":1.25,"a1":2.5,"text":"Hallo"}"#) {
            check(id == 3 && a0 == 1.25 && a1 == 2.5 && text == "Hallo", "final 字段")
        } else { check(false, "final 应解析") }

        if case .translation(let id, let text)? = NodeEvent.parse(#"{"ev":"translation","id":3,"text":"你好"}"#) {
            check(id == 3 && text == "你好", "translation 字段")
        } else { check(false, "translation 应解析") }

        if case .status(let code, let text, let id)? = NodeEvent.parse(#"{"ev":"status","code":"translate_failed","text":"x","id":7}"#) {
            check(code == "translate_failed" && text == "x" && id == 7, "status 带 id")
        } else { check(false, "status 带 id 应解析") }
        if case .status(_, _, let id)? = NodeEvent.parse(#"{"ev":"status","code":"audio_dropped","text":"y"}"#) {
            check(id == nil, "status 无 id")
        } else { check(false, "status 无 id 应解析") }

        if case .drained? = NodeEvent.parse(#"{"ev":"drained"}"#) {
            check(true, "drained 应解析")
        } else { check(false, "drained 应解析") }

        check(NodeEvent.parse(#"{"ev":"ready"}"#) == nil, "ready 缺 cold → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":3,"a0":1.0,"text":"x"}"#) == nil, "final 缺 a1 → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":3,"a0":1.0,"a1":2.0}"#) == nil, "final 缺 text → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":3,"a0":-1.0,"a1":2.0,"text":"x"}"#) == nil, "HC-B06: final 负时间 → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":3,"a0":2.0,"a1":1.0,"text":"x"}"#) == nil, "HC-B06: final 倒序时间 → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":3,"a0":1e999,"a1":2.0,"text":"x"}"#) == nil, "HC-B06: final 非有限时间 → nil")
        check(NodeEvent.parse(#"{"ev":"translation","text":"x"}"#) == nil, "translation 缺 id → nil")
        check(NodeEvent.parse(#"{"ev":"status","code":"c"}"#) == nil, "status 缺 text → nil")
        check(NodeEvent.parse(#"{"ev":"unknown"}"#) == nil, "未知 ev → nil")
        check(NodeEvent.parse("not json") == nil, "非 JSON → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":"abc","a0":1.0,"a1":2.0,"text":"x"}"#) == nil, "id 类型错 → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":0,"a0":1.0,"a1":2.0,"text":"x"}"#) == nil,
              "HC-B16：final 零 id 必须拒绝")
        check(NodeEvent.parse(#"{"ev":"translation","id":-1,"text":"x"}"#) == nil,
              "HC-B16：translation 负 id 必须拒绝")
        check(NodeEvent.parse(#"{"ev":"final","id":1,"a0":1.0,"a1":2.0,"text":" \n\t "}"#) == nil,
              "HC-B16：final 空白文本必须拒绝")
        check(NodeEvent.parse(#"{"ev":"translation","id":1,"text":"\n  "}"#) == nil,
              "HC-B16：translation 空白文本必须拒绝")
        check(NodeEvent.parse(#"{"ev":"ready","cold":1}"#) == nil, "cold 非布尔 → nil")
        check(NodeEvent.parse(#"{"ev":"final","id":9223372036854775807,"a0":1.0,"a1":2.0,"text":"x"}"#) == nil,
              "HC-B21：NodeEvent 必须拒绝 Int.max 而不能溢出")
        check(NodeEvent.parse(#"{"ev":"final","id":9223372036854775806,"a0":1.0,"a1":2.0,"text":"x"}"#) == nil,
              "HC-B21：NodeEvent 必须拒绝 Int.max-1 的不可精确 Double")
        check(NodeEvent.parse(#"{"ev":"final","id":9223372036854775808,"a0":1.0,"a1":2.0,"text":"x"}"#) == nil,
              "HC-B21：NodeEvent 必须拒绝 2^63")
        check(NodeEvent.parse(#"{"ev":"final","id":9223372036854775809,"a0":1.0,"a1":2.0,"text":"x"}"#) == nil,
              "HC-B21：NodeEvent 必须拒绝 2^63+1")
    }

    static func testIsFatal(_ check: (Bool, String) -> Void) {
        check(NodeEvent.isFatal(code: "protocol_error"), "protocol_error fatal")
        check(NodeEvent.isFatal(code: "engine_load_failed"), "engine_load_failed fatal")
        check(NodeEvent.isFatal(code: "internal_error"), "internal_error fatal")
        check(!NodeEvent.isFatal(code: "worker_crashed"), "worker_crashed 非 fatal")
        check(!NodeEvent.isFatal(code: "translate_failed"), "translate_failed 非 fatal")
        check(!NodeEvent.isFatal(code: "audio_dropped"), "audio_dropped 非 fatal")
    }

    static func testCloseReason(_ check: (Bool, String) -> Void) {
        let busyReason = Data([0x03, 0xF5]) + Data("busy".utf8)
        check(NodeEvent.closeReason(code: 1005, reasonData: busyReason) == 1013, "closeReason 1005+busy → 1013")
        check(NodeEvent.closeReason(code: 1005, reasonData: Data()) == 1005, "closeReason 1005 空载荷 → 1005")
        check(NodeEvent.closeReason(code: 1005, reasonData: nil) == 1005, "closeReason 1005 nil 载荷 → 1005")
        check(NodeEvent.closeReason(code: 1000, reasonData: nil) == 1000, "closeReason 1000 → 1000")
        check(NodeEvent.closeReason(code: 1005, reasonData: Data([0x03])) == 1005, "closeReason 载荷 <2 字节 → 原样")
        check(NodeEvent.closeReason(code: 1011, reasonData: busyReason) == 1011, "closeReason 1011 → 原样")
    }

    static func testReadyDeadline(_ check: (Bool, String) -> Void) {
        // 常量与 rslite / Python 客户端同值
        check(NodeSession.readyTimeoutSeconds == 15, "ready 基础超时应为 15s")
        check(NodeSession.readyLoadingMaxSeconds == 60, "loading 续期总上限应为 60s")

        // 场景 1：无 loading → 基础 15s 到点即超时
        check(NodeSession.readyDeadline(helloAt: 0, now: 0, current: 15, receivedLoading: false) == 15,
              "无 loading 时保持基础 15s")
        check(NodeSession.readyDeadline(helloAt: 0, now: 14.9, current: 15, receivedLoading: false) == 15,
              "无 loading 时 15s 前截止时间不变")

        // 场景 2：持续 loading（每 5s 一条）→ 截止时间一直被推到 now+15s，不会到点
        var deadline = NodeSession.readyDeadline(
            helloAt: 0, now: 0, current: 15, receivedLoading: false
        )
        for tick in stride(from: 5.0, through: 45.0, by: 5.0) {
            deadline = NodeSession.readyDeadline(
                helloAt: 0, now: tick, current: deadline, receivedLoading: true
            )
            check(deadline > tick, "持续 loading 在 \(tick)s 收到心跳时不应到点（截止 \(deadline)）")
        }
        check(deadline == 60, "持续 loading 的截止时间被 60s 上限截住（实际 \(deadline)）")

        // 场景 3：loading 停止 → 保持最后一次续期值，15s 后到点
        let stopped = NodeSession.readyDeadline(
            helloAt: 0, now: 10, current: 15, receivedLoading: true
        )
        check(stopped == 25, "loading 在 10s 到达时续到 25s（实际 \(stopped)）")
        check(NodeSession.readyDeadline(helloAt: 0, now: 24.9, current: stopped, receivedLoading: false) == 25,
              "loading 停止后 25s 前不超时")
        check(NodeSession.readyDeadline(helloAt: 0, now: 25, current: stopped, receivedLoading: false) == 25,
              "loading 停止 15s 后按 25s 到点")

        // 场景 4：持续 loading 超过 hello+60s → 仍在 60s 到点
        check(NodeSession.readyDeadline(helloAt: 0, now: 55, current: 60, receivedLoading: true) == 60,
              "接近 60s 上限时不再后移")
        check(NodeSession.readyDeadline(helloAt: 0, now: 70, current: 60, receivedLoading: true) == 60,
              "持续 loading 超过 60s 仍按 60s 到点")
        check(NodeSession.readyDeadline(helloAt: 100, now: 170, current: 160, receivedLoading: true) == 160,
              "上限跟着 helloAt 走（hello+60s）")

        // ReadyDeadlineBox 与纯函数同一套语义
        let box = ReadyDeadlineBox(helloAt: 0, current: 15)
        box.extend(now: 10)
        check(box.current == 25, "ReadyDeadlineBox 收到 loading 续到 25s（实际 \(box.current)）")
        box.extend(now: 50)
        check(box.current == 60, "ReadyDeadlineBox 续期不超过 60s（实际 \(box.current)）")
    }

    static func testLoadingEvent(_ check: (Bool, String) -> Void) {
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"loading","text":"正在加载模型","elapsed_s":5.25}"#) == 5.25,
              "loading 帧解析 elapsed_s 浮点")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"loading","text":"x","elapsed_s":3}"#) == 3,
              "loading 帧解析 elapsed_s 整数")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"loading","text":"x"}"#) == nil,
              "loading 缺 elapsed_s → nil")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"audio_dropped","text":"x","elapsed_s":3}"#) == nil,
              "非 loading 状态不取 elapsed_s")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"loading","text":"x","elapsed_s":true}"#) == nil,
              "elapsed_s 非数字 → nil")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"ready","cold":true}"#) == nil,
              "ready 帧不取 elapsed_s")
        check(NodeEvent.loadingElapsed(from: "not json") == nil, "非 JSON 不取 elapsed_s")

        // 老行为：loading 仍按 status 事件原样上报（SampleHandler 照旧能记录状态码）
        if case .status(let code, let text, let id)? = NodeEvent.parse(
            #"{"ev":"status","code":"loading","text":"正在加载模型","elapsed_s":1.5}"#
        ) {
            check(code == "loading" && text == "正在加载模型" && id == nil, "loading 仍解析成 status")
        } else {
            check(false, "loading 应解析成 status")
        }
    }

    static func testSessionLoadingCallback(_ check: (Bool, String) -> Void) {
        let events = Locked<[NodeEvent]>([])
        let loadings = Locked<[Double]>([])
        let closes = Locked<[Int]>([])
        let session = NodeSession(
            url: URL(string: "ws://127.0.0.1:1/v2/session")!,
            token: "gsk_test_fake_key_not_real",
            src: "de",
            dst: "zh",
            onEvent: { event in events.withValue { $0.append(event) } },
            onClose: { code in closes.withValue { $0.append(code) } },
            onLoading: { elapsed in loadings.withValue { $0.append(elapsed) } }
        )
        check(closes.current.isEmpty, "未 start 的会话不应触发 onClose")

        // 假帧：和现有 testParse 一样直接喂协议文本，不开真连接
        session.handle(eventText: #"{"ev":"status","code":"loading","text":"正在加载模型","elapsed_s":0.0}"#)
        session.handle(eventText: #"{"ev":"status","code":"loading","text":"正在加载模型","elapsed_s":5.25}"#)
        check(loadings.current == [0.0, 5.25], "NodeSession 收到 loading 时回调 elapsed_s（实际 \(loadings.current)）")
        check(events.current.count == 2, "loading 同时继续按事件上报（实际 \(events.current.count)）")
        check(NodeEvent.loadingElapsed(from: #"{"ev":"status","code":"loading","text":"x","elapsed_s":5.25}"#) == 5.25,
              "假帧 elapsed_s 可单独读取")

        session.handle(eventText: #"{"ev":"status","code":"audio_dropped","text":"y"}"#)
        check(loadings.current.count == 2, "非 loading 状态不触发 onLoading")

        session.handle(eventText: #"{"ev":"ready","cold":true}"#)
        check(loadings.current.count == 2, "ready 后不再触发 onLoading")
        check(events.current.count == 4, "ready 仍按事件上报（实际 \(events.current.count)）")
    }

    static func testPreReadyAudioBuffer(_ check: (Bool, String) -> Void) {
        let session = NodeSession(
            url: URL(string: "ws://127.0.0.1:1/v2/session")!,
            token: "gsk_test_fake_key_not_real",
            src: "de",
            dst: "zh",
            onEvent: { _ in },
            onClose: { _ in }
        )
        let frameBytes = PCMConverter.frameBytes
        let first = Data(repeating: 1, count: frameBytes)
        check(session.send(pcm16k: first) == .buffered, "ready 前 send 应返回 buffered")
        check(session.bufferedFrameCount == 1, "ready 前缓冲帧数递增")

        // 每帧用不同内容标识；第 151 帧到来时应淘汰最早的第 1 帧，仍只保留最新 150 帧。
        for marker in 2...151 {
            _ = session.send(pcm16k: Data(repeating: UInt8(marker), count: frameBytes))
        }
        check(session.bufferedFrameCount == 150, "ready 前缓冲帧数封顶 150")
        check(session.overflowDroppedFrameCount == 1, "超过 15 秒时只淘汰最旧的一帧")

        // 自测不建真连接；无 socket 时 ready 的补发等价于丢弃，关键是缓冲已清空且后续不再入缓冲。
        session.handle(eventText: #"{"ev":"ready","cold":false}"#)
        check(session.bufferedFrameCount == 0, "ready 后应清空缓冲")
        check(session.send(pcm16k: Data(repeating: 152, count: frameBytes)) == .dropped,
              "ready 后无 socket 的 send 不应再返回 buffered")

        session.close()
        check(session.send(pcm16k: Data(repeating: 153, count: frameBytes)) == .dropped,
              "close 后 send 应返回 dropped")
        check(session.bufferedFrameCount == 0, "close 后应释放缓冲")
    }

    static func testStartReadyWatchdog(_ check: (Bool, String) -> Void) {
        let closeCodes = Locked<[Int]>([])
        let eventCount = Locked(0)
        let closed = DispatchSemaphore(value: 0)
        let session = NodeSession(
            // 不可达地址让握手可能一直挂住，验证看门狗不依赖 send 完成回调。
            url: URL(string: "ws://100.64.0.1:9/v2/session")!,
            token: "gsk_test_fake_key_not_real",
            src: "de",
            dst: "zh",
            onEvent: { _ in eventCount.withValue { $0 += 1 } },
            onClose: { code in
                closeCodes.withValue { $0.append(code) }
                closed.signal()
            },
            readyTimeout: 0.3
        )

        // HC-B06：两次 start 只作重复调用 smoke，不统计真实建连次数。
        session.start()
        session.start()
        let arrived = closed.wait(timeout: .now() + 2) == .success
        check(arrived, "HC-B06: 不可达节点应在 2s 内结束会话")
        // 等待 cancel 触发的 delegate 回调，确认它和看门狗竞争时不会重复通知上层。
        Thread.sleep(forTimeInterval: 0.1)
        let codes = closeCodes.current
        check(codes.count == 1, "HC-B06: 不可达节点 onClose 只能回调一次（实际 \(codes)）")
        check(codes.first == 1001 || codes.first == 1006,
              "HC-B06: 不可达节点应以握手超时或连接失败结束（实际 \(codes)）")
        session.handle(eventText: #"{"ev":"ready","cold":true}"#)
        let eventsAfterClose = eventCount.current
        check(eventsAfterClose == 0, "HC-B06: notifyClosed 后的 ready 不应再上报事件（实际 \(eventsAfterClose)）")
        session.close()
    }

    static func testExplicitCloseDoesNotNotify(_ check: (Bool, String) -> Void) {
        let closeCount = Locked(0)
        let session = NodeSession(
            // 不可达地址让建连一直挂着；readyTimeout 拉长，避免看门狗抢先上报。
            url: URL(string: "ws://100.64.0.1:9/v2/session")!,
            token: "gsk_test_fake_key_not_real",
            src: "de",
            dst: "zh",
            onEvent: { _ in },
            onClose: { _ in closeCount.withValue { $0 += 1 } },
            readyTimeout: 30
        )

        session.start()
        // start 后立刻 close：URLSession 的取消回调不能变成 onClose。
        session.close()
        Thread.sleep(forTimeInterval: 0.5)
        let count = closeCount.current
        check(count == 0, "显式 close 后 onClose 不应回调（实际 \(count) 次）")
    }

    static func pcmChecks(sampleRate: Double, channels: Int, check: (Bool, String) -> Void) {
        let frameCount = Int(sampleRate)
        let amplitude = 8000.0
        let freq = 440.0
        var samples: [Int16] = []
        samples.reserveCapacity(frameCount * channels)
        for f in 0..<frameCount {
            let t = Double(f) / sampleRate
            let v = Int16(amplitude * sin(2.0 * Double.pi * freq * t))
            for _ in 0..<channels { samples.append(v) }
        }
        let inputRMS = rms(samples)

        let converted = PCMConverter.convert(interleavedInt16: samples, sampleRate: sampleRate, channels: channels)
        check(abs(converted.count - 32_000) <= 3_200,
              "PCM \(Int(sampleRate))Hz \(channels)ch 输出总字节 ≈ 32000（实际 \(converted.count)）")
        let outputRMS = rmsInt16Data(converted)
        let relDiff = inputRMS > 0 ? abs(outputRMS - inputRMS) / inputRMS : 0
        check(relDiff < 0.20, "PCM \(Int(sampleRate))Hz \(channels)ch RMS 相差 <20%（实际 \(relDiff)）")

        guard let sampleBuffer = makeSampleBuffer(samples, sampleRate: sampleRate, channels: channels) else {
            check(false, "PCM \(Int(sampleRate))Hz \(channels)ch 构造 CMSampleBuffer 失败")
            return
        }
        let frames = PCMConverter().append(sampleBuffer)
        var total = 0
        var all3200 = true
        for fr in frames {
            total += fr.count
            if fr.count != 3200 { all3200 = false }
        }
        check(all3200, "PCM \(Int(sampleRate))Hz \(channels)ch 每帧 3200 字节")
        check(!frames.isEmpty, "PCM \(Int(sampleRate))Hz \(channels)ch append 有帧")
        check(abs(total - 32_000) <= 3_200,
              "PCM \(Int(sampleRate))Hz \(channels)ch append 总字节 ≈ 32000（实际 \(total)）")
    }

    static func rms(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for s in samples {
            let v = Double(s)
            sum += v * v
        }
        return (sum / Double(samples.count)).squareRoot()
    }

    static func rmsInt16Data(_ data: Data) -> Double {
        let count = data.count / 2
        guard count > 0 else { return 0 }
        var sum = 0.0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let p = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                let v = Double(p[i])
                sum += v * v
            }
        }
        return (sum / Double(count)).squareRoot()
    }

    static func makeSampleBuffer(_ samples: [Int16], sampleRate: Double, channels: Int) -> CMSampleBuffer? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(2 * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(2 * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else { return nil }

        let byteCount = samples.count * 2
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copied = samples.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        let frames = samples.count / channels
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(sampleRate)),
            presentationTimeStamp: CMTime(value: 0, timescale: Int32(sampleRate)),
            decodeTimeStamp: CMTime.invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }
        return sampleBuffer
    }

/// 造指定格式的 1 秒 440Hz 正弦 CMSampleBuffer，用于测试 PCMConverter.append
        /// 若 leftChannelOnly=true，仅左声道有信号，右声道全 0
        /// 若 rightChannelOnly=true，仅右声道有信号，左声道全 0
        static func makeTestSampleBuffer(
            sampleRate: Double,
            channels: Int,
            isFloat: Bool,
            isBigEndian: Bool,
            isNonInterleaved: Bool,
            leftChannelOnly: Bool = false,
            rightChannelOnly: Bool = false
        ) -> CMSampleBuffer? {
            let frames = Int(sampleRate)
            let amplitude = 0.5
            let freq = 440.0
            var samples: [Float] = []
            samples.reserveCapacity(frames * channels)
            for f in 0..<frames {
                let t = Double(f) / sampleRate
                let v = Float(amplitude * sin(2.0 * Double.pi * freq * t))
                for ch in 0..<channels {
                    if leftChannelOnly && ch > 0 {
                        samples.append(0.0)
                    } else if rightChannelOnly && ch == 0 {
                        samples.append(0.0)
                    } else {
                        samples.append(v)
                    }
                }
            }

        let bytesPerSample = isFloat ? 4 : 2
        let byteCount = samples.count * bytesPerSample
        var data = Data(count: byteCount)

        data.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            guard let base = dst.baseAddress else { return }
            let bytePtr = base.assumingMemoryBound(to: UInt8.self)

            if isFloat {
                if isNonInterleaved {
                    for ch in 0..<channels {
                        for f in 0..<frames {
                            let sample = samples[f * channels + ch]
                            let offset = (ch * frames + f) * bytesPerSample
                            let bits = sample.bitPattern
                            if isBigEndian {
                                bytePtr[offset] = UInt8(bits >> 24)
                                bytePtr[offset + 1] = UInt8((bits >> 16) & 0xFF)
                                bytePtr[offset + 2] = UInt8((bits >> 8) & 0xFF)
                                bytePtr[offset + 3] = UInt8(bits & 0xFF)
                            } else {
                                bytePtr[offset] = UInt8(bits & 0xFF)
                                bytePtr[offset + 1] = UInt8((bits >> 8) & 0xFF)
                                bytePtr[offset + 2] = UInt8((bits >> 16) & 0xFF)
                                bytePtr[offset + 3] = UInt8(bits >> 24)
                            }
                        }
                    }
                } else {
                    for f in 0..<frames {
                        for ch in 0..<channels {
                            let sample = samples[f * channels + ch]
                            let offset = (f * channels + ch) * bytesPerSample
                            let bits = sample.bitPattern
                            if isBigEndian {
                                bytePtr[offset] = UInt8(bits >> 24)
                                bytePtr[offset + 1] = UInt8((bits >> 16) & 0xFF)
                                bytePtr[offset + 2] = UInt8((bits >> 8) & 0xFF)
                                bytePtr[offset + 3] = UInt8(bits & 0xFF)
                            } else {
                                bytePtr[offset] = UInt8(bits & 0xFF)
                                bytePtr[offset + 1] = UInt8((bits >> 8) & 0xFF)
                                bytePtr[offset + 2] = UInt8((bits >> 16) & 0xFF)
                                bytePtr[offset + 3] = UInt8(bits >> 24)
                            }
                        }
                    }
                }
            } else {
                var intSamples: [Int16] = []
                intSamples.reserveCapacity(samples.count)
                for s in samples {
                    intSamples.append(Int16(max(-32768, min(32767, Int(s * 32767.0)))))
                }
                if isNonInterleaved {
                    for ch in 0..<channels {
                        for f in 0..<frames {
                            let sample = intSamples[f * channels + ch]
                            let offset = (ch * frames + f) * bytesPerSample
                            if isBigEndian {
                                bytePtr[offset] = UInt8((sample >> 8) & 0xFF)
                                bytePtr[offset + 1] = UInt8(sample & 0xFF)
                            } else {
                                bytePtr[offset] = UInt8(sample & 0xFF)
                                bytePtr[offset + 1] = UInt8((sample >> 8) & 0xFF)
                            }
                        }
                    }
                } else {
                    for f in 0..<frames {
                        for ch in 0..<channels {
                            let sample = intSamples[f * channels + ch]
                            let offset = (f * channels + ch) * bytesPerSample
                            if isBigEndian {
                                bytePtr[offset] = UInt8((sample >> 8) & 0xFF)
                                bytePtr[offset + 1] = UInt8(sample & 0xFF)
                            } else {
                                bytePtr[offset] = UInt8(sample & 0xFF)
                                bytePtr[offset + 1] = UInt8((sample >> 8) & 0xFF)
                            }
                        }
                    }
                }
            }
        }

        var flags = AudioFormatFlags(kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked)
        if isFloat {
            flags = flags | kAudioFormatFlagIsFloat
        }
        if isBigEndian {
            flags = flags | kAudioFormatFlagIsBigEndian
        }
        if isNonInterleaved {
            flags = flags | kAudioFormatFlagIsNonInterleaved
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: UInt32(bytesPerSample * (isNonInterleaved ? 1 : channels)),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerSample * (isNonInterleaved ? 1 : channels)),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: UInt32(bytesPerSample * 8),
            mReserved: 0
        )

        var formatDescription: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: nil,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else { return nil }

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        let copied = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(sampleRate)),
            presentationTimeStamp: CMTime(value: 0, timescale: Int32(sampleRate)),
            decodeTimeStamp: CMTime.invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frames,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }
        return sampleBuffer
    }

    static func testCMSampleBufferPaths(_ check: (Bool, String) -> Void) {
        let expectedTotal = 32000
        let tolerance = 3200
        let expectedNormRMS = 0.5 / sqrt(2.0)
        let monoMixExpectedRMS = expectedNormRMS / 2.0  // (L+R)/2 混音：单声道幅度减半
        let rmsTolerance = 0.20
        let minCorrelation = 0.95

        func runTest(
            name: String,
            sampleRate: Double,
            channels: Int,
            isFloat: Bool,
            isBigEndian: Bool,
            isNonInterleaved: Bool,
            expectedRMS: Double? = nil,
            leftChannelOnly: Bool = false,
            rightChannelOnly: Bool = false
        ) {
            guard let sampleBuffer = makeTestSampleBuffer(
                sampleRate: sampleRate,
                channels: channels,
                isFloat: isFloat,
                isBigEndian: isBigEndian,
                isNonInterleaved: isNonInterleaved,
                leftChannelOnly: leftChannelOnly,
                rightChannelOnly: rightChannelOnly
            ) else {
                check(false, "\(name) 构造 CMSampleBuffer 失败")
                return
            }

            let converter = PCMConverter()
            let frames = converter.append(sampleBuffer)

            var total = 0
            var all3200 = true
            for fr in frames {
                total += fr.count
                if fr.count != 3200 { all3200 = false }
            }
            check(all3200, "\(name) 每帧 3200 字节")
            check(!frames.isEmpty, "\(name) append 有帧")
            check(abs(total - expectedTotal) <= tolerance,
                  "\(name) 总字节 ≈ 32000（实际 \(total)）")

            let outputData = Data(frames.joined())
            let outputNormRMS = rmsInt16DataNormalized(outputData)
            let targetRMS = expectedRMS ?? expectedNormRMS
            let relDiff = targetRMS > 0 ? abs(outputNormRMS - targetRMS) / targetRMS : 0
            check(relDiff < rmsTolerance, "\(name) 归一化 RMS 相差 <20%（预期 \(targetRMS)，实际 \(outputNormRMS)，相对差 \(relDiff)）")

            let corr = maxNormalizedCrossCorrelation(output: outputData)
            check(corr >= minCorrelation, "\(name) 波形相关性 ≥ 0.95（实际 \(corr)）")
        }

        // 原有三组测试（双声道同信号，混音后幅度不变）
        runTest(name: "44.1kHz立体声Int16大端交错", sampleRate: 44100, channels: 2, isFloat: false, isBigEndian: true, isNonInterleaved: false)
        runTest(name: "48kHz立体声Int16小端交错", sampleRate: 48000, channels: 2, isFloat: false, isBigEndian: false, isNonInterleaved: false)
        runTest(name: "48kHz立体声Float32非交错", sampleRate: 48000, channels: 2, isFloat: true, isBigEndian: false, isNonInterleaved: true)

        // 新增：左声道 440Hz、右声道静音的 48kHz Int16 小端交错
        // 混音 (L+R)/2 后幅度减半，预期 RMS = (0.5/√2)/2 ≈ 0.1768
        runTest(
            name: "48kHz左声道440Hz右声道静音Int16小端交错",
            sampleRate: 48000,
            channels: 2,
            isFloat: false,
            isBigEndian: false,
            isNonInterleaved: false,
            expectedRMS: monoMixExpectedRMS,
            leftChannelOnly: true
        )

        // 新增：右声道 440Hz、左声道静音的 48kHz Int16 小端交错
        // 证明是混音而不是挑声道：只取左声道时 RMS≈0 会失败
        runTest(
            name: "48kHz右声道440Hz左声道静音Int16小端交错",
            sampleRate: 48000,
            channels: 2,
            isFloat: false,
            isBigEndian: false,
            isNonInterleaved: false,
            expectedRMS: monoMixExpectedRMS,
            rightChannelOnly: true
        )
    }

    static func rmsInt16DataNormalized(_ data: Data) -> Double {
        let count = data.count / 2
        guard count > 0 else { return 0 }
        var sum = 0.0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let p = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                let v = Double(p[i]) / 32768.0
                sum += v * v
            }
        }
        return (sum / Double(count)).squareRoot()
    }

    /// 归一化互相关：在 ±maxShift 范围内寻找最大相关性
    /// 输入：输出波形与同频率理想正弦波（16kHz 采样）
    /// 返回：最大相关性系数（-1 到 1），要求 ≥ 0.95
    static func maxNormalizedCrossCorrelation(
        output: Data,
        expectedFrequency: Double = 440.0,
        outputSampleRate: Double = 16000.0,
        maxShift: Int = 40
    ) -> Double {
        let count = output.count / 2
        guard count > 0 else { return 0 }

        var outputSamples: [Double] = []
        outputSamples.reserveCapacity(count)
        output.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let p = base.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                outputSamples.append(Double(p[i]) / 32768.0)
            }
        }

        // 生成理想正弦波
        var idealSamples: [Double] = []
        idealSamples.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / outputSampleRate
            idealSamples.append(sin(2.0 * Double.pi * expectedFrequency * t))
        }

        // 归一化
        let outputMean = outputSamples.reduce(0, +) / Double(count)
        let idealMean = idealSamples.reduce(0, +) / Double(count)

        var outputCentered: [Double] = []
        var idealCentered: [Double] = []
        outputCentered.reserveCapacity(count)
        idealCentered.reserveCapacity(count)
        for i in 0..<count {
            outputCentered.append(outputSamples[i] - outputMean)
            idealCentered.append(idealSamples[i] - idealMean)
        }

        let outputNorm = (outputCentered.map { $0 * $0 }.reduce(0, +)).squareRoot()
        let idealNorm = (idealCentered.map { $0 * $0 }.reduce(0, +)).squareRoot()

        guard outputNorm > 0 && idealNorm > 0 else { return 0 }

        var maxCorr = 0.0
        for shift in -maxShift...maxShift {
            var corr = 0.0
            let startOut = max(0, shift)
            let startIdeal = max(0, -shift)
            let len = min(count - startOut, count - startIdeal)
            guard len > 100 else { continue } // 需要足够重叠

            for k in 0..<len {
                corr += outputCentered[startOut + k] * idealCentered[startIdeal + k]
            }
            corr /= outputNorm * idealNorm
            if corr > maxCorr { maxCorr = corr }
        }
        return maxCorr
    }

    static func extractFrames(from sampleBuffer: CMSampleBuffer, startFrame: Int, frameCount: Int) -> CMSampleBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        let presTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timescale = duration.timescale
        let timing = CMSampleTimingInfo(
            duration: CMTime(value: Int64(frameCount), timescale: timescale),
            presentationTimeStamp: CMTime(value: Int64(startFrame), timescale: presTime.timescale),
            decodeTimeStamp: CMTime.invalid
        )
        var newBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: [timing],
            sampleBufferOut: &newBuffer
        )
        guard status == noErr, let newBuffer else { return nil }

        let totalFrames = CMSampleBufferGetNumSamples(newBuffer)
        guard totalFrames >= frameCount else { return newBuffer }

        let duration2 = CMSampleBufferGetDuration(newBuffer)
        let presTime2 = CMSampleBufferGetPresentationTimeStamp(newBuffer)
        let timescale2 = duration2.timescale
        var timing2 = CMSampleTimingInfo(
            duration: CMTime(value: Int64(frameCount), timescale: timescale2),
            presentationTimeStamp: CMTime(value: 0, timescale: presTime2.timescale),
            decodeTimeStamp: CMTime.invalid
        )
        var finalBuffer: CMSampleBuffer?
        let status2 = CMSampleBufferCreate(
            allocator: nil,
            dataBuffer: CMSampleBufferGetDataBuffer(newBuffer),
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing2,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &finalBuffer
        )
        guard status2 == noErr, let finalBuffer else { return nil }
        return finalBuffer
    }
}

/// 自测里给节点回调收集结果用：回调跑在 URLSession / 看门狗的队列上，和断言所在线程并发，
/// 读写都必须过锁。值只经 withValue / current 访问，所以 unchecked 是安全的。
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    @discardableResult
    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: Value { withValue { $0 } }
}

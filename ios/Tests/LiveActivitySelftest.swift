import Foundation

/// 硬约束 HC-B25 的行为面：LiveActivityTracker 在活动被用户滑掉（.dismissed）或系统结束（.ended）后，
/// 必须清空旧会话与去重缓存、阻止继续推 update，并在仍处于采集时重新拉起新活动。
@main
struct LiveActivitySelftest {
    @MainActor
    private final class MockActivity {
        let id: String
        var state: LiveActivityLifecycleState
        var updates: [String] = []
        var endedWith: [String] = []

        init(id: String, state: LiveActivityLifecycleState = .active) {
            self.id = id
            self.state = state
        }

        func makeSession() -> LiveActivityTracker<String>.ActivitySession {
            LiveActivityTracker.ActivitySession(
                id: id,
                state: { self.state },
                update: { self.updates.append($0) },
                end: { self.endedWith.append($0) }
            )
        }
    }

    @MainActor
    static func main() async {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        var clock = Date(timeIntervalSince1970: 1000)
        var created: [MockActivity] = []
        var startRequests: [(source: String, state: String)] = []
        var invalidateCount = 0

        let tracker = LiveActivityTracker<String>(
            minInterval: 0.05,
            now: { clock },
            startActivity: { sourceName, state in
                startRequests.append((sourceName, state))
                let mock = MockActivity(id: "act-\(created.count + 1)")
                created.append(mock)
                return mock.makeSession()
            },
            onInvalidate: {
                invalidateCount += 1
            }
        )

        // 1. 锁屏滑掉（.dismissed）后即使状态未变，sync(capturing: true) 也必须清缓存并重建
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s1")
        let a1 = created[0]
        a1.state = .dismissed
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s1")
        check(
            created.count == 2 && a1.updates.isEmpty && tracker.session?.id == "act-2"
                && startRequests.last?.state == "s1",
            "HC-B25：锁屏滑掉（.dismissed）后即使字幕未变，sync(capturing: true) 也必须重新拉起活动"
        )

        // 2. 系统结束（.ended）后 sync 必须重建新活动，不得向已结束活动推 update
        let a2 = created[1]
        a2.state = .ended
        clock = clock.addingTimeInterval(2)
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s2")
        check(
            created.count == 3 && a2.updates.isEmpty && tracker.session?.id == "act-3"
                && startRequests.last?.state == "s2",
            "HC-B25：活动变为 .ended 后 sync 必须清空并重建新活动，不得继续 update 旧活动"
        )

        // 3. 节流尾随更新等待期间活动被滑掉：push 时不得调 update，而应立即重新拉起最新状态
        let a3 = created[2]
        clock = clock.addingTimeInterval(0.01)
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s3")
        a3.state = .dismissed
        clock = clock.addingTimeInterval(0.1)
        try? await Task.sleep(for: .milliseconds(120))
        check(
            created.count == 4 && a3.updates.isEmpty && tracker.session?.id == "act-4"
                && startRequests.last?.state == "s3",
            "HC-B25：尾随更新触发 push 前若活动已失效，不得调 update 并应重新拉起最新状态"
        )

        // 4. activityStateUpdates 主动失效：.active 和旧活动 id 不误伤，当前活动 .dismissed/.ended 立即清空
        let a4 = created[3]
        let baseInvalidates = invalidateCount
        tracker.handleStateChange(.active, for: a4.id)
        tracker.handleStateChange(.dismissed, for: "stale-old-id")
        let keptWhenActiveOrStale = tracker.session?.id == a4.id && invalidateCount == baseInvalidates
        tracker.handleStateChange(.dismissed, for: a4.id)
        check(
            keptWhenActiveOrStale && tracker.session == nil && tracker.lastPushed == nil
                && tracker.lastPushAt == .distantPast && invalidateCount == baseInvalidates + 1,
            "HC-B25：activityStateUpdates 收到当前活动的 .dismissed 必须主动清空会话与去重状态，且不受旧 id 误伤"
        )

        tracker.sync(capturing: true, sourceName: "麦克风", state: "s4")
        let a5 = created[4]
        tracker.handleStateChange(.ended, for: a5.id)
        check(
            tracker.session == nil && tracker.lastPushed == nil && tracker.lastPushAt == .distantPast,
            "HC-B25：activityStateUpdates 收到当前活动的 .ended 也必须主动失效"
        )

        // 5. 活动已失效时停止采集，只清理状态不再调 end
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s5")
        let a6 = created[5]
        a6.state = .dismissed
        tracker.sync(capturing: false, sourceName: "麦克风", state: "s5")
        check(
            a6.endedWith.isEmpty && tracker.session == nil,
            "HC-B25：活动已失效时停止采集应仅清状态，不向已滑掉活动补发 end"
        )

        // 6. 活跃态正常更新、同状态去重、停止时正常结束
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s6")
        let a7 = created[6]
        clock = clock.addingTimeInterval(1)
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s7")
        tracker.sync(capturing: true, sourceName: "麦克风", state: "s7")
        tracker.sync(capturing: false, sourceName: "麦克风", state: "s7")
        check(
            a7.updates == ["s7"] && a7.endedWith == ["s7"] && tracker.session == nil && created.count == 7,
            "HC-B25：活跃态应正常更新、同状态去重并在停止采集时正常 end"
        )

        // 7. 拉起失败（startActivity 返回 nil）后 10 秒内不再重复请求，避免每次 sync 都打无效请求
        var failClock = Date(timeIntervalSince1970: 5000)
        var failAttemptStates: [String] = []
        var failCreated: [MockActivity] = []
        let failTracker = LiveActivityTracker<String>(
            minInterval: 0.05,
            now: { failClock },
            startActivity: { _, state in
                failAttemptStates.append(state)
                // 前三次请求模拟系统拒绝，第四次起（成功分支）拉起活动。
                guard failAttemptStates.count >= 4 else { return nil }
                let mock = MockActivity(id: "fail-act-\(failCreated.count + 1)")
                failCreated.append(mock)
                return mock.makeSession()
            }
        )

        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f1")
        failClock = failClock.addingTimeInterval(3)
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f2")
        failClock = failClock.addingTimeInterval(5)
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f3")
        check(
            failAttemptStates == ["f1"],
            "HC-B25：startActivity 返回 nil 后 10 秒内多次 sync 只请求一次（实际 \(failAttemptStates)）"
        )

        // 到第 10 秒允许再次请求
        failClock = failClock.addingTimeInterval(2)
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f2")
        check(
            failAttemptStates == ["f1", "f2"],
            "HC-B25：失败冷却满 10 秒后 sync 应再次请求（实际 \(failAttemptStates)）"
        )

        // 采集结束（end）清掉冷却限制，紧接着重新开始必须立即请求
        failTracker.sync(capturing: false, sourceName: "麦克风", state: "f2")
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f3")
        check(
            failAttemptStates == ["f1", "f2", "f3"],
            "HC-B25：采集结束后重新开始应在同一次 sync 立即请求，不受旧失败冷却限制"
        )

        // 请求成功后清掉限制：活动被滑掉后的第一次重开仍在下一次 sync 立即尝试
        failClock = failClock.addingTimeInterval(10)
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f4")
        failTracker.handleStateChange(.dismissed, for: failCreated[0].id)
        failTracker.sync(capturing: true, sourceName: "麦克风", state: "f4")
        check(
            failCreated.count == 2 && failTracker.session?.id == "fail-act-2"
                && failAttemptStates == ["f1", "f2", "f3", "f4", "f4"],
            "HC-B25：请求成功后活动被滑掉，下一次 sync 必须立即重新请求（实际 \(failAttemptStates)）"
        )

        if failures.isEmpty {
            print("LIVE ACTIVITY SELFTEST OK")
        } else {
            failures.forEach { print("FAIL: \($0)") }
            exit(1)
        }
    }
}

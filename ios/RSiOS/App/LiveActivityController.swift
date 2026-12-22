import ActivityKit
import Foundation

/// 熄屏后的字幕出口：锁屏 / 灵动岛实时活动。
///
/// 只在主 App 里管：广播扩展不能开实时活动。开始采集时（麦克风或广播，App 此刻在前台）
/// 开一次，之后跟着最新句对更新，采集结束就关掉；若用户从锁屏滑掉或系统结束，
/// 立即失效并在仍在采集时重新拉起。
@MainActor
final class LiveActivityController {
    private var stateTask: Task<Void, Never>?
    private let tracker: LiveActivityTracker<SubtitleActivityAttributes.ContentState>

    /// 系统给实时活动的更新预算有限：句子来得再快也最多每秒推一次，
    /// 中间的变化合并成最后一次（尾随更新），不丢最后一句。
    private static let minInterval: TimeInterval = 1

    /// 进程被杀时实时活动不会跟着结束，会在锁屏上冻结好几个小时；下次启动再开一个就成了两个。
    /// 所以启动时只接管第一个仍活跃的，其余非已清除的直接结束。
    init() {
        tracker = LiveActivityTracker(minInterval: Self.minInterval)
        tracker.startActivity = { [weak self] sourceName, state in
            self?.startActivity(sourceName: sourceName, state: state)
        }
        tracker.onInvalidate = { [weak self] in
            self?.stateTask?.cancel()
            self?.stateTask = nil
        }

        let existing = Activity<SubtitleActivityAttributes>.activities
        var adopted: Activity<SubtitleActivityAttributes>?
        for item in existing {
            let lifecycle = Self.mapState(item.activityState)
            if adopted == nil, lifecycle.isActive {
                adopted = item
            } else if lifecycle != .dismissed {
                let handle = ActivityHandle(activity: item)
                Task.detached { await handle.activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
        if let adopted {
            tracker.adopt(makeSession(for: adopted))
            observeStateUpdates(for: adopted)
        }
    }

    func sync(capturing: Bool, sourceName: String, state: SubtitleActivityAttributes.ContentState) {
        tracker.sync(capturing: capturing, sourceName: sourceName, state: state)
    }

    private func startActivity(
        sourceName: String,
        state: SubtitleActivityAttributes.ContentState
    ) -> LiveActivityTracker<SubtitleActivityAttributes.ContentState>.ActivitySession? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        do {
            let activity = try Activity.request(
                attributes: SubtitleActivityAttributes(sourceName: sourceName),
                content: ActivityContent(state: state, staleDate: nil)
            )
            observeStateUpdates(for: activity)
            return makeSession(for: activity)
        } catch {
            // 用户在系统设置里关了实时活动、或 App 不在前台：没有锁屏字幕，采集照常继续。
            return nil
        }
    }

    private func makeSession(
        for activity: Activity<SubtitleActivityAttributes>
    ) -> LiveActivityTracker<SubtitleActivityAttributes.ContentState>.ActivitySession {
        let handle = ActivityHandle(activity: activity)
        return LiveActivityTracker.ActivitySession(
            id: activity.id,
            state: { Self.mapState(handle.activity.activityState) },
            update: { newState in
                Task.detached { await handle.activity.update(ActivityContent(state: newState, staleDate: nil)) }
            },
            end: { finalState in
                Task.detached {
                    await handle.activity.end(
                        ActivityContent(state: finalState, staleDate: nil),
                        dismissalPolicy: .default
                    )
                }
            }
        )
    }

    private func observeStateUpdates(for activity: Activity<SubtitleActivityAttributes>) {
        let id = activity.id
        let updates = activity.activityStateUpdates
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in updates {
                guard !Task.isCancelled else { return }
                let mapped = Self.mapState(state)
                self?.tracker.handleStateChange(mapped, for: id)
                if !mapped.isActive {
                    break
                }
            }
        }
    }

    private static func mapState(_ state: ActivityState) -> LiveActivityLifecycleState {
        switch state {
        case .pending: return .pending
        case .active: return .active
        case .ended: return .ended
        case .dismissed: return .dismissed
        case .stale: return .stale
        @unknown default: return .ended
        }
    }
}

/// Activity 没标 Sendable，但 update/end/activityState 读取只交由主线程句柄触发或 ActivityKit 串行处理；
/// 句柄只读，可以 unchecked。
private struct ActivityHandle: @unchecked Sendable {
    let activity: Activity<SubtitleActivityAttributes>
}

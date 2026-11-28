import Foundation

/// 与 ActivityKit.ActivityState 对应的纯状态，供主 App 控制器与命令行自测共用。
enum LiveActivityLifecycleState: Equatable, Sendable {
    case pending
    case active
    case ended
    case dismissed
    case stale

    var isActive: Bool {
        self == .active
    }
}

/// 锁屏实时活动的纯状态与节流调度（不依赖 ActivityKit）。
///
/// 当系统结束或用户在锁屏滑掉实时活动时，`activity` 对象本身不会自动变成 nil；
/// 必须在状态变更回调和每次 `sync` / `push` 前检验活跃状态，失效后清空缓存并允许重新拉起。
@MainActor
final class LiveActivityTracker<State: Equatable & Sendable> {
    struct ActivitySession {
        let id: String
        let state: @MainActor () -> LiveActivityLifecycleState
        let update: @MainActor (State) -> Void
        let end: @MainActor (State) -> Void
    }

    private(set) var session: ActivitySession?
    private(set) var lastPushed: State?
    private(set) var lastPushAt = Date.distantPast
    private var trailingUpdate: Task<Void, Never>?

    private let minInterval: TimeInterval
    private let now: () -> Date
    var startActivity: (@MainActor (String, State) -> ActivitySession?)?
    var onInvalidate: (@MainActor () -> Void)?

    init(
        minInterval: TimeInterval = 1,
        now: @escaping () -> Date = Date.init,
        startActivity: (@MainActor (String, State) -> ActivitySession?)? = nil,
        onInvalidate: (@MainActor () -> Void)? = nil
    ) {
        self.minInterval = minInterval
        self.now = now
        self.startActivity = startActivity
        self.onInvalidate = onInvalidate
    }

    func adopt(_ existing: ActivitySession) {
        invalidateSession()
        session = existing
    }

    func handleStateChange(_ newState: LiveActivityLifecycleState, for id: String) {
        guard session?.id == id else { return }
        if !newState.isActive {
            invalidateSession()
        }
    }

    func sync(capturing: Bool, sourceName: String, state: State) {
        invalidateIfInactive()
        guard capturing else {
            end(with: state)
            return
        }
        if session == nil {
            start(sourceName: sourceName, state: state)
            return
        }
        guard state != lastPushed else { return }
        let wait = minInterval - now().timeIntervalSince(lastPushAt)
        trailingUpdate?.cancel()
        if wait <= 0 {
            push(state, sourceName: sourceName)
        } else {
            trailingUpdate = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.push(state, sourceName: sourceName)
            }
        }
    }

    private func start(sourceName: String, state: State) {
        guard let created = startActivity?(sourceName, state) else {
            invalidateSession()
            return
        }
        session = created
        lastPushed = state
        lastPushAt = now()
    }

    private func push(_ state: State, sourceName: String) {
        invalidateIfInactive()
        guard let session else {
            start(sourceName: sourceName, state: state)
            return
        }
        lastPushed = state
        lastPushAt = now()
        session.update(state)
    }

    private func end(with state: State) {
        trailingUpdate?.cancel()
        trailingUpdate = nil
        invalidateIfInactive()
        guard let current = session else { return }
        invalidateSession()
        current.end(state)
    }

    private func invalidateIfInactive() {
        guard let session else { return }
        if !session.state().isActive {
            invalidateSession()
        }
    }

    private func invalidateSession() {
        trailingUpdate?.cancel()
        trailingUpdate = nil
        session = nil
        lastPushed = nil
        lastPushAt = .distantPast
        onInvalidate?()
    }
}

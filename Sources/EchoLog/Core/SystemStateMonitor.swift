import Foundation
import AppKit
import Combine

public enum SystemLifecycleEvent: String {
    case systemWillSleep = "系统即将休眠 / 合盖"
    case systemDidWake = "系统已唤醒"
    case screenDidSleep = "屏幕已息屏"
    case screenDidWake = "屏幕已点亮"
    case screenLocked = "屏幕已锁定"
    case screenUnlocked = "屏幕已解锁"
    case sessionResigned = "用户会话已切换离开"
    case sessionBecameActive = "用户会话已恢复活跃"
}

@MainActor
public final class SystemStateMonitor: ObservableObject {
    @Published public private(set) var isSystemSleeping: Bool = false
    @Published public private(set) var isScreenSleeping: Bool = false
    @Published public private(set) var isScreenLocked: Bool = false
    @Published public private(set) var isSessionActive: Bool = true

    public var onLifecycleEvent: ((SystemLifecycleEvent) -> Void)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    public init() {
        startObserving()
    }

    deinit {
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        for obs in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
    }

    private func startObserving() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isSystemSleeping = true
                    self.onLifecycleEvent?(.systemWillSleep)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isSystemSleeping = false
                    self.isScreenSleeping = false
                    self.onLifecycleEvent?(.systemDidWake)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenSleeping = true
                    self.onLifecycleEvent?(.screenDidSleep)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenSleeping = false
                    self.onLifecycleEvent?(.screenDidWake)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isSessionActive = false
                    self.onLifecycleEvent?(.sessionResigned)
                }
            }
        )

        workspaceObservers.append(
            wsCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isSessionActive = true
                    self.onLifecycleEvent?(.sessionBecameActive)
                }
            }
        )

        let distCenter = DistributedNotificationCenter.default()

        distributedObservers.append(
            distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenLocked = true
                    self.onLifecycleEvent?(.screenLocked)
                }
            }
        )

        distributedObservers.append(
            distCenter.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isScreenLocked = false
                    self.isScreenSleeping = false
                    self.isSystemSleeping = false
                    self.onLifecycleEvent?(.screenUnlocked)
                }
            }
        )
    }

    public func blockingPauseReason(pauseOnSleep: Bool, pauseOnScreenLock: Bool) -> String? {
        if pauseOnSleep && isSystemSleeping {
            return "系统休眠"
        }
        if !isSessionActive {
            return "用户会话已切换"
        }
        if pauseOnScreenLock && isScreenLocked {
            return "屏幕已锁定"
        }
        if pauseOnScreenLock && isScreenSleeping {
            return "屏幕已息屏"
        }
        return nil
    }
}

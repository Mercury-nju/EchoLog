import Foundation
import ServiceManagement
import Combine

@MainActor
public final class LaunchAtLoginManager: ObservableObject {
    @Published public private(set) var isEnabled: Bool = false
    @Published public private(set) var statusDescription: String = ""

    public init() {
        refreshStatus()
    }

    public func refreshStatus() {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled:
            isEnabled = true
            statusDescription = "已启用开机自动启动"
        case .requiresApproval:
            isEnabled = false
            statusDescription = "需在「系统设置 → 登录项」中允许"
        case .notRegistered:
            isEnabled = false
            statusDescription = "未开启开机启动"
        case .notFound:
            isEnabled = false
            statusDescription = "请将 EchoLog.app 放入「应用程序」文件夹后开启"
        @unknown default:
            isEnabled = false
            statusDescription = "状态未知"
        }
    }

    public func setEnabled(_ enable: Bool) {
        let service = SMAppService.mainApp
        do {
            if enable {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            NSLog("[EchoLog] SMAppService error: %@", error.localizedDescription)
        }
        refreshStatus()
    }
}

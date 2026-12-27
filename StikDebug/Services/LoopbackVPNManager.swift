import Foundation
import NetworkExtension
import UIKit

/// Manages the built-in loopback VPN (LoopbackVPN packet-tunnel extension).
final class LoopbackVPNManager: ObservableObject {
    static let shared = LoopbackVPNManager()

    @Published var statusText: String = ""
    @Published var isRunning: Bool = false
    @Published var needsSettings: Bool = false

    private var providerBundleIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "org.desert7030.opal2821") + ".LoopbackVPN"
    }

    private func loadAll() async throws -> [NETunnelProviderManager] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[NETunnelProviderManager], Error>) in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error { cont.resume(throwing: error) }
                else { cont.resume(returning: managers ?? []) }
            }
        }
    }

    private func save(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    private func load(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    private func statusName(_ status: NEVPNStatus) -> String {
        switch status {
        case .connected: return "已连接"
        case .connecting: return "连接中"
        case .disconnecting: return "断开中"
        case .disconnected: return "未连接"
        case .invalid: return "未配置"
        case .reasserting: return "重连中"
        @unknown default: return "未知"
        }
    }

    /// 启动时自动连接：仅当目标地址是回环地址（10.7.0.1）时才启用。
    @MainActor
    func autoStart() async {
        guard DeviceConnectionContext.targetIPAddress == DeviceConnectionContext.defaultTargetIPAddress else { return }
        await start()
    }

    @MainActor
    func start() async {
        statusText = "配置中…"
        needsSettings = false
        do {
            var manager = try await loadAll().first {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerBundleIdentifier
            }
            if manager == nil {
                let m = NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = providerBundleIdentifier
                proto.serverAddress = "10.7.0.0"
                m.protocolConfiguration = proto
                m.localizedDescription = "JIT助手 Loopback VPN"
                m.isEnabled = true
                try await save(m)
                manager = m
            }
            guard let m = manager else { return }
            m.isEnabled = true
            try await save(m)
            try await load(m)
            switch m.connection.status {
            case .connected:
                statusText = "已连接"
                isRunning = true
                return
            case .connecting, .reasserting:
                statusText = statusName(m.connection.status)
                isRunning = true
                return
            default:
                break
            }
            try m.connection.startVPNTunnel()
            statusText = "正在启动，如弹出系统授权请点允许"
            isRunning = true
        } catch {
            statusText = "失败：\(error.localizedDescription)"
            isRunning = false
            needsSettings = true
        }
    }

    /// 打开系统设置（VPN 配置在系统的 VPN 页面或本 App 设置页里）。
    @MainActor
    func openSystemSettings() {
        if let url = URL(string: "App-Prefs:root=VPN"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    @MainActor
    func refresh() async {
        do {
            let manager = try await loadAll().first {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerBundleIdentifier
            }
            if let m = manager {
                statusText = statusName(m.connection.status)
                isRunning = (m.connection.status == .connected || m.connection.status == .connecting)
            } else {
                statusText = "未配置"
                isRunning = false
            }
        } catch {
            statusText = "查询失败：\(error.localizedDescription)"
        }
    }
}

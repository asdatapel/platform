import Foundation
import Observation
import UserNotifications

#if canImport(UIKit)
import UIKit
#endif

public struct AsdaDeviceRegistration: Encodable, Sendable {
    public let deviceToken: String
    public let appID: String
    public let platform: String
    public let deviceName: String

    enum CodingKeys: String, CodingKey {
        case deviceToken = "device_token"
        case appID = "app_id"
        case platform
        case deviceName = "device_name"
    }

    public init(deviceToken: String, appID: String, platform: String = "ios", deviceName: String) {
        self.deviceToken = deviceToken
        self.appID = appID
        self.platform = platform
        self.deviceName = deviceName
    }
}

public struct AsdaPushTestResponse: Decodable, Sendable {
    public let ok: Bool
    public let sent: Int
    public let failed: Int

    public init(ok: Bool = true, sent: Int = 0, failed: Int = 0) {
        self.ok = ok
        self.sent = sent
        self.failed = failed
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case sent
        case sentCount = "sent_count"
        case failed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        if let s = try c.decodeIfPresent(Int.self, forKey: .sent) {
            self.sent = s
        } else {
            self.sent = try c.decodeIfPresent(Int.self, forKey: .sentCount) ?? 0
        }
        self.failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
    }
}

/// Manages push notification authorization and syncs FCM tokens with canonical `/api/v1/<app>/push/devices`
/// (or `/api/v1/push/devices` / `/api/v1/devices` for personal companion).
@MainActor
@Observable
public final class AsdaPushManager {
    public let api: AsdaAPIClient
    public let appID: String
    public let devicesPath: String
    public let testPath: String

    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    public private(set) var fcmToken: String?
    public private(set) var isSynced = false
    public private(set) var lastSyncError: String?
    public private(set) var lastSyncedAt: Date?

    public init(
        api: AsdaAPIClient,
        appID: String,
        devicesPath: String? = nil,
        testPath: String? = nil
    ) {
        self.api = api
        self.appID = appID
        self.devicesPath = devicesPath ?? "/api/v1/\(appID)/push/devices"
        self.testPath = testPath ?? "/api/v1/\(appID)/push/test"
    }

    public func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    public func requestAuthorizationAndRegister() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            await refreshAuthorizationStatus()
            if granted {
                #if canImport(UIKit)
                UIApplication.shared.registerForRemoteNotifications()
                #endif
            }
        } catch {
            lastSyncError = "Permission request failed: \(error.localizedDescription)"
        }
    }

    public func updateFCMToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if fcmToken != trimmed {
            fcmToken = trimmed
            isSynced = false
        }
        Task {
            await syncDeviceToken()
        }
    }

    public func syncDeviceToken() async {
        guard let token = fcmToken, !token.isEmpty else { return }
        guard let authToken = api.tokenProvider(), !authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            isSynced = false
            return
        }

        let reg = AsdaDeviceRegistration(
            deviceToken: token,
            appID: appID,
            platform: "ios",
            deviceName: AsdaAuthClient.defaultDeviceName
        )
        do {
            let _: AsdaOKResponse = try await api.request(
                method: "POST",
                path: devicesPath,
                body: reg,
                triggerUnauthorizedHandler: false
            )
            isSynced = true
            lastSyncError = nil
            lastSyncedAt = Date()
        } catch {
            isSynced = false
            lastSyncError = error.localizedDescription
        }
    }

    public func unregisterCurrentDevice() async {
        guard let token = fcmToken, !token.isEmpty else { return }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? token
        let _: AsdaOKResponse? = try? await api.request(
            method: "DELETE",
            path: "\(devicesPath)/\(encoded)",
            triggerUnauthorizedHandler: false
        )
        isSynced = false
    }

    public func sendTestPush() async throws -> AsdaPushTestResponse {
        try await api.request(method: "POST", path: testPath)
    }

    public var authorizationLabel: String {
        switch authorizationStatus {
        case .authorized: return "Authorized"
        case .denied: return "Denied"
        case .notDetermined: return "Not Requested"
        case .provisional: return "Provisional"
        case .ephemeral: return "Ephemeral"
        @unknown default: return "Unknown"
        }
    }
}

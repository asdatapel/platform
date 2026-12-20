import CryptoKit
import Foundation

#if canImport(AuthenticationServices)
import AuthenticationServices
#endif

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct AsdaUser: Codable, Identifiable, Equatable, Sendable {
    public let id: Int64
    public let email: String
    public let displayName: String
    public let createdAt: Int64
    public let updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case displayName = "display_name"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(id: Int64, email: String, displayName: String, createdAt: Int64 = 0, updatedAt: Int64 = 0) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int64.self, forKey: .id)
        self.email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        self.createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        self.updatedAt = try c.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
    }
}

public struct AsdaAuthResponse: Codable, Sendable {
    public let token: String
    public let user: AsdaUser
}

public struct AsdaPATInfo: Codable, Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    public let scopes: String
    public let createdAt: Int64
    public let expiresAt: Int64?
    public let lastUsedAt: Int64?
    public let revokedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case scopes
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case lastUsedAt = "last_used_at"
        case revokedAt = "revoked_at"
    }
}

public struct AsdaPATCreated: Codable, Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    public let scopes: String
    public let token: String
}

/// Standardized per-app auth client targeting `/api/v1/<app>/auth/*` (Email OTP, Google, Sign in with Apple,
/// `/me` profile/deletion, and user-scoped MCP Personal Access Tokens).
@MainActor
public final class AsdaAuthClient {
    public let api: AsdaAPIClient
    public let authPrefix: String

    public init(api: AsdaAPIClient, appID: String) {
        self.api = api
        self.authPrefix = "/api/v1/\(appID)/auth"
    }

    public init(api: AsdaAPIClient, authPrefix: String) {
        self.api = api
        self.authPrefix = authPrefix.hasSuffix("/") ? String(authPrefix.dropLast()) : authPrefix
    }

    public func requestEmailCode(email: String) async throws {
        struct Req: Encodable { let email: String }
        let _: AsdaOKResponse = try await api.request(
            method: "POST",
            path: "\(authPrefix)/email/request",
            body: Req(email: email),
            authenticated: false,
            triggerUnauthorizedHandler: false
        )
    }

    public func verifyEmailCode(
        email: String,
        code: String,
        displayName: String = "",
        deviceName: String? = nil
    ) async throws -> AsdaAuthResponse {
        struct Req: Encodable {
            let email: String
            let code: String
            let display_name: String
            let device_name: String
        }
        return try await api.request(
            method: "POST",
            path: "\(authPrefix)/email/verify",
            body: Req(email: email, code: code, display_name: displayName, device_name: deviceName ?? Self.defaultDeviceName),
            authenticated: false,
            triggerUnauthorizedHandler: false
        )
    }

    public func signInWithGoogle(
        idToken: String,
        deviceName: String? = nil
    ) async throws -> AsdaAuthResponse {
        struct Req: Encodable {
            let id_token: String
            let device_name: String
        }
        return try await api.request(
            method: "POST",
            path: "\(authPrefix)/google",
            body: Req(id_token: idToken, device_name: deviceName ?? Self.defaultDeviceName),
            authenticated: false,
            triggerUnauthorizedHandler: false
        )
    }

    public func signInWithApple(
        identityToken: String,
        displayName: String = "",
        deviceName: String? = nil
    ) async throws -> AsdaAuthResponse {
        struct Req: Encodable {
            let identity_token: String
            let display_name: String
            let device_name: String
        }
        return try await api.request(
            method: "POST",
            path: "\(authPrefix)/apple",
            body: Req(identity_token: identityToken, display_name: displayName, device_name: deviceName ?? Self.defaultDeviceName),
            authenticated: false,
            triggerUnauthorizedHandler: false
        )
    }

    public func getMe() async throws -> AsdaUser {
        try await api.request(method: "GET", path: "\(authPrefix)/me")
    }

    public func updateMe(displayName: String) async throws -> AsdaUser {
        struct Req: Encodable { let display_name: String }
        return try await api.request(method: "PUT", path: "\(authPrefix)/me", body: Req(display_name: displayName))
    }

    public func deleteMe() async throws {
        let _: AsdaOKResponse = try await api.request(method: "DELETE", path: "\(authPrefix)/me")
    }

    public func logout() async {
        let _: AsdaOKResponse? = try? await api.request(
            method: "POST",
            path: "\(authPrefix)/logout",
            triggerUnauthorizedHandler: false
        )
    }

    public func listPATs() async throws -> [AsdaPATInfo] {
        struct Resp: Decodable { let tokens: [AsdaPATInfo] }
        let resp: Resp = try await api.request(method: "GET", path: "\(authPrefix)/tokens")
        return resp.tokens
    }

    public func createPAT(name: String, scopes: String = "mcp:read mcp:write", expiresDays: Int64 = 90) async throws -> AsdaPATCreated {
        struct Req: Encodable {
            let name: String
            let scopes: String
            let expires_days: Int64
        }
        return try await api.request(
            method: "POST",
            path: "\(authPrefix)/tokens",
            body: Req(name: name, scopes: scopes, expires_days: expiresDays)
        )
    }

    public func revokePAT(id: Int64) async throws {
        let _: AsdaOKResponse = try await api.request(method: "DELETE", path: "\(authPrefix)/tokens/\(id)")
    }

    public static var defaultDeviceName: String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }
}

#if canImport(AuthenticationServices)
public struct AsdaAppleCredential: Sendable {
    public let identityToken: String
    public let displayName: String
    public let email: String?

    public init(identityToken: String, displayName: String, email: String?) {
        self.identityToken = identityToken
        self.displayName = displayName
        self.email = email
    }
}

/// Async wrapper around `ASAuthorizationController` for Sign in with Apple.
@MainActor
public final class AsdaAppleSignInCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AsdaAppleCredential, Error>?

    public override init() {
        super.init()
    }

    public func signIn() async throws -> AsdaAppleCredential {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            let provider = ASAuthorizationAppleIDProvider()
            let request = provider.createRequest()
            request.requestedScopes = [.fullName, .email]
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if canImport(UIKit)
        for scene in UIApplication.shared.connectedScenes {
            if let ws = scene as? UIWindowScene, let win = ws.windows.first(where: { $0.isKeyWindow }) ?? ws.windows.first {
                return win
            }
        }
        return ASPresentationAnchor()
        #else
        return NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let cred = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = cred.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8),
              !idToken.isEmpty else {
            continuation?.resume(throwing: AsdaAPIError.serverError(statusCode: 401, code: "apple_auth_failed", message: "Apple Sign-In did not return an identity token."))
            continuation = nil
            return
        }
        let formattedName = [cred.fullName?.givenName, cred.fullName?.familyName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        continuation?.resume(returning: AsdaAppleCredential(identityToken: idToken, displayName: formattedName, email: cred.email))
        continuation = nil
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

/// Google OAuth 2.0 + PKCE (`S256`) helper using `ASWebAuthenticationSession` (zero Google SDK required).
@MainActor
public final class AsdaGoogleSignInHelper: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var authSession: ASWebAuthenticationSession?

    public override init() {
        super.init()
    }

    public func signIn(clientID: String, redirectScheme: String) async throws -> String {
        let verifier = Self.randomURLSafeString(byteCount: 32)
        let challenge = Self.sha256Base64URL(verifier)
        let state = Self.randomURLSafeString(byteCount: 16)
        let redirectURI = "\(redirectScheme):/oauth2redirect/google"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let authURL = comps.url else { throw AsdaAPIError.invalidURL }

        let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: redirectScheme) { url, err in
                if let err {
                    cont.resume(throwing: err)
                } else if let url {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: AsdaAPIError.serverError(statusCode: 0, code: "oauth_cancelled", message: "Google sign-in cancelled."))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            session.start()
        }
        self.authSession = nil

        let cbComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        let items = cbComps?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value {
            throw AsdaAPIError.serverError(statusCode: 401, code: "google_auth_failed", message: "Google sign-in failed: \(err)")
        }
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw AsdaAPIError.serverError(statusCode: 401, code: "google_auth_failed", message: "Invalid Google OAuth callback.")
        }

        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var bodyComps = URLComponents()
        bodyComps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
        ]
        tokenReq.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: tokenReq)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AsdaAPIError.serverError(statusCode: 401, code: "google_auth_failed", message: "Google token exchange failed.")
        }
        struct TokenResp: Decodable { let id_token: String? }
        let decoded = try JSONDecoder().decode(TokenResp.self, from: data)
        guard let idToken = decoded.id_token, !idToken.isEmpty else {
            throw AsdaAPIError.serverError(statusCode: 401, code: "google_auth_failed", message: "Google did not return an ID token.")
        }
        return idToken
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        for scene in UIApplication.shared.connectedScenes {
            if let ws = scene as? UIWindowScene, let win = ws.windows.first(where: { $0.isKeyWindow }) ?? ws.windows.first {
                return win
            }
        }
        return ASPresentationAnchor()
        #else
        return NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }

    public static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    public static func sha256Base64URL(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return base64URL(Data(digest))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
#endif

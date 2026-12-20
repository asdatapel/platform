import Foundation

public enum AsdaAPIError: LocalizedError, Sendable, Equatable {
    case notConfigured
    case invalidURL
    case unauthorized
    case unreachable(String)
    case serverError(statusCode: Int, code: String, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Server connection or credentials are not configured."
        case .invalidURL:
            return "Invalid server URL."
        case .unauthorized:
            return "Your session expired (401). Please sign in again."
        case .unreachable(let detail):
            return "Cannot reach server: \(detail)"
        case .serverError(let statusCode, _, let message):
            return message.isEmpty ? "Server returned HTTP \(statusCode)." : message
        case .decodingError(let detail):
            return "Failed to decode server response: \(detail)"
        }
    }

    public var statusCode: Int? {
        switch self {
        case .unauthorized:
            return 401
        case .serverError(let code, _, _):
            return code
        default:
            return nil
        }
    }
}

public struct AsdaErrorEnvelope: Decodable, Sendable {
    public let error: String
    public let code: String?
}

public struct AsdaOKResponse: Decodable, Sendable {
    public let ok: Bool

    public init(ok: Bool = true) {
        self.ok = ok
    }
}

public struct AsdaConditionalResponse<T: Sendable>: Sendable {
    public let value: T?
    public let etag: String?
    public let notModified: Bool

    public init(value: T?, etag: String?, notModified: Bool) {
        self.value = value
        self.etag = etag
        self.notModified = notModified
    }
}

/// Standardized async HTTP client with Bearer auth injection, JSON error decoding,
/// conditional ETag fetches, and a centralized 401 sign-out callback.
@MainActor
public final class AsdaAPIClient {
    public var baseURLProvider: () -> URL?
    public var tokenProvider: () -> String?
    public var onUnauthorized: (@MainActor () -> Void)?

    private let session: URLSession
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    public init(
        baseURLProvider: @escaping () -> URL?,
        tokenProvider: @escaping () -> String?,
        onUnauthorized: (@MainActor () -> Void)? = nil,
        session: URLSession? = nil
    ) {
        self.baseURLProvider = baseURLProvider
        self.tokenProvider = tokenProvider
        self.onUnauthorized = onUnauthorized
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 120
            self.session = URLSession(configuration: cfg)
        }
    }

    public func buildURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard let base = baseURLProvider() else { throw AsdaAPIError.invalidURL }
        let normalizedBase = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard var components = URLComponents(string: "\(normalizedBase)\(normalizedPath)") else {
            throw AsdaAPIError.invalidURL
        }
        if !queryItems.isEmpty {
            let existing = components.queryItems ?? []
            components.queryItems = existing + queryItems
        }
        guard let url = components.url else { throw AsdaAPIError.invalidURL }
        return url
    }

    public func healthCheck() async throws -> String {
        let (data, _) = try await requestRaw(
            method: "GET",
            path: "/healthz",
            authenticated: false,
            triggerUnauthorizedHandler: false
        )
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ok"
    }

    public func request<Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: (any Encodable)? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval? = nil,
        authenticated: Bool = true,
        requireToken: Bool = false,
        triggerUnauthorizedHandler: Bool = true
    ) async throws -> Response {
        var bodyData: Data?
        var contentType: String?
        if let body {
            bodyData = try encoder.encode(AnyEncodable(body))
            contentType = "application/json"
        }

        let (data, _) = try await requestRaw(
            method: method,
            path: path,
            queryItems: queryItems,
            bodyData: bodyData,
            contentType: contentType,
            headers: headers,
            timeout: timeout,
            authenticated: authenticated,
            requireToken: requireToken,
            triggerUnauthorizedHandler: triggerUnauthorizedHandler
        )

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw AsdaAPIError.decodingError(error.localizedDescription)
        }
    }

    public func requestIfModified<Response: Decodable & Sendable>(
        path: String,
        etag: String?,
        queryItems: [URLQueryItem] = [],
        timeout: TimeInterval? = nil
    ) async throws -> AsdaConditionalResponse<Response> {
        var headers: [String: String] = [:]
        if let etag, !etag.isEmpty {
            headers["If-None-Match"] = etag
        }

        let url = try buildURL(path: path, queryItems: queryItems)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout { req.timeoutInterval = timeout }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let (data, http) = try await performRaw(req)
        let newETag = http.value(forHTTPHeaderField: "ETag") ?? etag
        if http.statusCode == 304 {
            return AsdaConditionalResponse(value: nil, etag: newETag, notModified: true)
        }
        try validateHTTP(http, data: data, triggerUnauthorizedHandler: true)
        do {
            let decoded = try decoder.decode(Response.self, from: data)
            return AsdaConditionalResponse(value: decoded, etag: newETag, notModified: false)
        } catch {
            throw AsdaAPIError.decodingError(error.localizedDescription)
        }
    }

    public func requestRaw(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        bodyData: Data? = nil,
        contentType: String? = nil,
        headers: [String: String] = [:],
        timeout: TimeInterval? = nil,
        authenticated: Bool = true,
        requireToken: Bool = false,
        triggerUnauthorizedHandler: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let url = try buildURL(path: path, queryItems: queryItems)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout {
            req.timeoutInterval = timeout
        }
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        if authenticated {
            let token = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if requireToken && token.isEmpty {
                throw AsdaAPIError.notConfigured
            }
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        }

        if let bodyData {
            req.httpBody = bodyData
            if let contentType {
                req.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let (data, http) = try await performRaw(req)
        try validateHTTP(http, data: data, triggerUnauthorizedHandler: triggerUnauthorizedHandler)
        return (data, http)
    }

    private func performRaw(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw AsdaAPIError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AsdaAPIError.serverError(statusCode: 0, code: "invalid_response", message: "Non-HTTP response")
        }
        return (data, http)
    }

    private func validateHTTP(_ http: HTTPURLResponse, data: Data, triggerUnauthorizedHandler: Bool) throws {
        if http.statusCode == 401 {
            if triggerUnauthorizedHandler {
                onUnauthorized?()
            }
            if let env = try? decoder.decode(AsdaErrorEnvelope.self, from: data), !env.error.isEmpty {
                throw AsdaAPIError.serverError(statusCode: 401, code: env.code ?? "unauthorized", message: env.error)
            }
            throw AsdaAPIError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            if let env = try? decoder.decode(AsdaErrorEnvelope.self, from: data), !env.error.isEmpty {
                throw AsdaAPIError.serverError(statusCode: http.statusCode, code: env.code ?? "server_error", message: env.error)
            }
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AsdaAPIError.serverError(statusCode: http.statusCode, code: "server_error", message: text)
        }
    }
}

private struct AnyEncodable: Encodable {
    private let _encode: (Encoder) throws -> Void
    init(_ wrapped: any Encodable) {
        self._encode = { try wrapped.encode(to: $0) }
    }
    func encode(to encoder: Encoder) throws {
        try _encode(encoder)
    }
}

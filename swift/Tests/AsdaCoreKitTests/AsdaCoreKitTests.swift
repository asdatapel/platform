import Foundation
import XCTest
@testable import AsdaCoreKit

private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class AsdaCoreKitTests: XCTestCase {
    private func makeStubSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    @MainActor
    func testAPIClientBearerAnd401Callback() async throws {
        var sawAuthHeader: String?
        var unauthorizedTriggered = false

        StubURLProtocol.handler = { req in
            sawAuthHeader = req.value(forHTTPHeaderField: "Authorization")
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = Data(#"{"error":"session expired","code":"unauthorized"}"#.utf8)
            return (resp, body)
        }

        let client = AsdaAPIClient(
            baseURLProvider: { URL(string: "https://example.com") },
            tokenProvider: { "tabs_secret123" },
            onUnauthorized: { unauthorizedTriggered = true },
            session: makeStubSession()
        )

        do {
            let _: AsdaOKResponse = try await client.request(method: "GET", path: "/api/v1/tabs/auth/me")
            XCTFail("Expected 401 error")
        } catch let err as AsdaAPIError {
            XCTAssertEqual(err.statusCode, 401)
            XCTAssertEqual(err.errorDescription, "session expired")
        }
        XCTAssertEqual(sawAuthHeader, "Bearer tabs_secret123")
        XCTAssertTrue(unauthorizedTriggered)
    }

    @MainActor
    func testConditionalETagNotModified() async throws {
        var sawIfNoneMatch: String?
        StubURLProtocol.handler = { req in
            sawIfNoneMatch = req.value(forHTTPHeaderField: "If-None-Match")
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 304,
                httpVersion: nil,
                headerFields: ["ETag": "\"v2\""]
            )!
            return (resp, Data())
        }

        let client = AsdaAPIClient(
            baseURLProvider: { URL(string: "https://example.com") },
            tokenProvider: { "tok" },
            session: makeStubSession()
        )

        let res: AsdaConditionalResponse<AsdaOKResponse> = try await client.requestIfModified(
            path: "/api/v1/tabs/trips/1",
            etag: "\"v2\""
        )
        XCTAssertEqual(sawIfNoneMatch, "\"v2\"")
        XCTAssertTrue(res.notModified)
        XCTAssertNil(res.value)
        XCTAssertEqual(res.etag, "\"v2\"")
    }

    @MainActor
    func testAuthClientEmailAppleAndPAT() async throws {
        var paths: [String] = []
        StubURLProtocol.handler = { req in
            paths.append("\(req.httpMethod ?? "GET") \(req.url?.path ?? "")")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch req.url?.path {
            case "/api/v1/tabs/auth/apple":
                return (resp, Data(#"{"token":"tabs_abc","user":{"id":7,"email":"a@b.com","display_name":"Alice"}}"#.utf8))
            case "/api/v1/tabs/auth/tokens":
                if req.httpMethod == "POST" {
                    return (resp, Data(#"{"id":9,"name":"Claude","scopes":"mcp:read","token":"tabs_pat_xyz"}"#.utf8))
                }
                return (resp, Data(#"{"tokens":[{"id":9,"name":"Claude","scopes":"mcp:read","created_at":100}]}"#.utf8))
            default:
                return (resp, Data(#"{"ok":true}"#.utf8))
            }
        }

        let client = AsdaAPIClient(
            baseURLProvider: { URL(string: "https://example.com") },
            tokenProvider: { "tabs_abc" },
            session: makeStubSession()
        )
        let auth = AsdaAuthClient(api: client, appID: "tabs")
        let apple = try await auth.signInWithApple(identityToken: "id_tok", displayName: "Alice")
        XCTAssertEqual(apple.token, "tabs_abc")
        XCTAssertEqual(apple.user.displayName, "Alice")

        let pat = try await auth.createPAT(name: "Claude", scopes: "mcp:read")
        XCTAssertEqual(pat.token, "tabs_pat_xyz")
        let list = try await auth.listPATs()
        XCTAssertEqual(list.count, 1)
        try await auth.deleteMe()
        XCTAssertEqual(paths, [
            "POST /api/v1/tabs/auth/apple",
            "POST /api/v1/tabs/auth/tokens",
            "GET /api/v1/tabs/auth/tokens",
            "DELETE /api/v1/tabs/auth/me",
        ])
    }

    func testOdinFFIRoundTrip() throws {
        struct Echo: Codable, Equatable { let msg: String }
        let res: Echo = try OdinFFI.callJSON(
            Echo(msg: "hello"),
            invoke: { cstr in strdup(cstr) },
            freeResult: { ptr in free(ptr) }
        )
        XCTAssertEqual(res, Echo(msg: "hello"))
    }
}

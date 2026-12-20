import Foundation

/// Generic helpers for calling Odin C-ABI functions that take/return heap-allocated UTF-8 JSON C strings.
public enum OdinFFI {
    public static func callString(
        _ input: String,
        invoke: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?,
        freeResult: (UnsafeMutablePointer<CChar>?) -> Void
    ) -> String? {
        input.withCString { cstr in
            guard let ptr = invoke(cstr) else { return nil }
            defer { freeResult(ptr) }
            return String(cString: ptr)
        }
    }

    public static func callJSON<Req: Encodable, Resp: Decodable>(
        _ request: Req,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder(),
        invoke: (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?,
        freeResult: (UnsafeMutablePointer<CChar>?) -> Void
    ) throws -> Resp {
        let reqData = try encoder.encode(request)
        guard let reqString = String(data: reqData, encoding: .utf8) else {
            throw AsdaAPIError.decodingError("Failed to encode FFI request as UTF-8.")
        }
        guard let outString = callString(reqString, invoke: invoke, freeResult: freeResult),
              let outData = outString.data(using: .utf8) else {
            throw AsdaAPIError.decodingError("Odin FFI returned null or invalid UTF-8.")
        }
        return try decoder.decode(Resp.self, from: outData)
    }
}

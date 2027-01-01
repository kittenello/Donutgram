import Foundation
import DGPluginModel

public struct DGPluginHTTPResponse {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public func json(url: String) throws -> DGPluginJSON {
        guard let text = String(data: body, encoding: .utf8) else { throw DGPluginError(code: "invalid_response", message: "public response must contain valid utf8 text") }
        let result: DGPluginJSON = .object(["url": .string(url), "status": .number(Double(status)), "headers": .object(headers.mapValues(DGPluginJSON.string)), "body": .string(text)])
        guard try JSONEncoder().encode(result).count <= 60 * 1024 else { throw DGPluginError(code: "quota_exceeded", message: "encoded public response exceeds bridge quota") }
        return result
    }

    public static func parse(_ data: Data, method: String, endOfStream: Bool) throws -> DGPluginHTTPResponse? {
        var decoder = Decoder()
        return try decoder.append(data, method: method, endOfStream: endOfStream)
    }

    public struct Decoder {
        private var data = Data()
        private var offset = 0
        private var searchStart = 0
        private var remainingInterim = 8
        private var head: (Int, [String: String])?
        private var result = Data()
        private var chunks = 0
        private var expectedLength: Int?

        public init() {}

        public mutating func append(_ fragment: Data, method: String, endOfStream: Bool) throws -> DGPluginHTTPResponse? {
            guard fragment.count <= 96 * 1024 - data.count else { throw DGPluginError(code: "quota_exceeded", message: "public response exceeds wire quota") }
            data.append(fragment)
            if head == nil { head = try readHeaders(endOfStream: endOfStream) }
            guard let (status, headers) = head else { return nil }
            let remaining = data[offset...]
            let body: Data
            if method == "HEAD" || status == 204 {
                guard remaining.isEmpty else { throw DGPluginError(code: "invalid_response", message: "unexpected response body") }
                body = Data()
            } else if headers["transfer-encoding"] != nil {
                guard let decoded = try decodeChunks(endOfStream: endOfStream) else { return nil }
                body = decoded
            } else if let length = expectedLength {
                guard length <= 48 * 1024 else { throw DGPluginError(code: "quota_exceeded", message: "public response body exceeds quota") }
                guard remaining.count <= length else { throw DGPluginError(code: "invalid_response", message: "response exceeds declared content length") }
                if remaining.count < length {
                    guard !endOfStream else { throw DGPluginError(code: "invalid_response", message: "truncated public response") }
                    return nil
                }
                body = Data(remaining)
            } else {
                guard remaining.count <= 48 * 1024 else { throw DGPluginError(code: "quota_exceeded", message: "public response body exceeds quota") }
                guard endOfStream else { return nil }
                body = Data(remaining)
            }
            guard status != 205 || body.isEmpty else { throw DGPluginError(code: "invalid_response", message: "unexpected reset-content body") }
            let visible = headers.filter { ["content-type", "etag", "last-modified", "cache-control"].contains($0.key) }
            return DGPluginHTTPResponse(status: status, headers: visible, body: body)
        }

        private mutating func readHeaders(endOfStream: Bool) throws -> (Int, [String: String])? {
            let headerBudget = 16 * 1024 - offset
            guard let boundary = data.range(of: Data([13, 10, 13, 10]), in: searchStart ..< data.count) else {
                searchStart = max(offset, data.count - 3)
                let partialBoundary = (1 ... 3).contains { length in
                    data.count - offset - length <= headerBudget && data.suffix(length).elementsEqual([UInt8(13), 10, 13].prefix(length))
                }
                guard data.count - offset <= headerBudget || partialBoundary, !endOfStream else { throw DGPluginError(code: "invalid_response", message: "public response headers are missing or oversized") }
                return nil
            }
            guard boundary.lowerBound - offset <= headerBudget, let headerText = String(data: data[offset..<boundary.lowerBound], encoding: .utf8), headerText.unicodeScalars.allSatisfy({ $0.value == 9 || $0.value == 10 || $0.value == 13 || ($0.value >= 32 && $0.value <= 126) }) else { throw DGPluginError(code: "invalid_response", message: "invalid public response headers") }
            let lines = headerText.components(separatedBy: "\r\n")
            guard let statusLine = lines.first, statusLine.utf8.count <= 256, !statusLine.utf8.contains(13), !statusLine.utf8.contains(10) else { throw DGPluginError(code: "invalid_response", message: "invalid status line") }
            let pieces = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard pieces.count >= 2, ["HTTP/1.1", "HTTP/1.0"].contains(String(pieces[0])), pieces[1].count == 3, pieces[1].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let status = Int(pieces[1]), status >= 100, status <= 599 else { throw DGPluginError(code: "invalid_response", message: "unsupported public response status") }
            guard !(300 ... 399).contains(status) else { throw DGPluginError(code: "redirect_denied", message: "public request redirects are not followed") }
            guard lines.count <= 65 else { throw DGPluginError(code: "quota_exceeded", message: "too many response headers") }
            var headers: [String: String] = [:]
            let token = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
            for line in lines.dropFirst() {
                guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { throw DGPluginError(code: "invalid_response", message: "malformed response header") }
                let name = String(line[..<colon]).lowercased()
                let rawValue = line[line.index(after: colon)...]
                guard !name.isEmpty, name.utf8.count <= 128, name.unicodeScalars.allSatisfy(token.contains), (headers[name] == nil || !["content-length", "transfer-encoding", "content-encoding", "content-type", "etag", "last-modified"].contains(name)),
                      rawValue.unicodeScalars.allSatisfy({ $0.value == 9 || ($0.value >= 32 && $0.value <= 126) }) else { throw DGPluginError(code: "invalid_response", message: "ambiguous response headers") }
                let value = rawValue.trimmingCharacters(in: .whitespaces)
                if name == "cache-control", let previous = headers[name] {
                    headers[name] = previous + ", " + value
                } else {
                    headers[name] = value
                }
            }
            if status < 200 {
                guard [100, 102, 103].contains(status), pieces[0] == "HTTP/1.1",
                      headers["content-length"] == nil, headers["transfer-encoding"] == nil else {
                    throw DGPluginError(code: "invalid_response", message: "unsupported interim response")
                }
                let consumed = boundary.upperBound - offset
                guard remainingInterim > 0, consumed <= headerBudget else {
                    throw DGPluginError(code: "quota_exceeded", message: "too many interim response headers")
                }
                offset = boundary.upperBound
                searchStart = offset
                remainingInterim -= 1
                return try readHeaders(endOfStream: endOfStream)
            }
            guard headers["content-encoding"] == nil || headers["content-encoding"]?.lowercased() == "identity" else { throw DGPluginError(code: "invalid_response", message: "compressed responses are not accepted") }
            guard headers["transfer-encoding"] == nil || headers["transfer-encoding"]?.lowercased() == "chunked", headers["transfer-encoding"] == nil || headers["content-length"] == nil else { throw DGPluginError(code: "invalid_response", message: "ambiguous response framing") }
            if let length = headers["content-length"] {
                guard !length.isEmpty, length.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      status != 204, status != 205 || length.utf8.allSatisfy({ $0 == 48 }) else {
                    throw DGPluginError(code: "invalid_response", message: "invalid response length")
                }
                expectedLength = Int(length) ?? Int.max
            }
            if status == 204 && headers["transfer-encoding"] != nil {
                throw DGPluginError(code: "invalid_response", message: "unexpected no-content framing")
            }
            offset = boundary.upperBound
            return (status, headers)
        }

        private mutating func decodeChunks(endOfStream: Bool) throws -> Data? {
            var offset = self.offset
            while offset <= data.count {
                guard let lineEnd = data.range(of: Data([13, 10]), in: offset ..< data.count) else {
                    guard data.count - offset <= 16, !endOfStream else { throw DGPluginError(code: "invalid_response", message: "invalid chunk header") }
                    return nil
                }
                let sizeData = data[offset ..< lineEnd.lowerBound]
                guard !sizeData.isEmpty, sizeData.count <= 8, sizeData.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }), let sizeText = String(data: sizeData, encoding: .ascii), let size = Int(sizeText, radix: 16) else { throw DGPluginError(code: "invalid_response", message: "unsupported chunk framing") }
                offset = lineEnd.upperBound
                guard chunks < 1024, size <= 48 * 1024 - result.count else { throw DGPluginError(code: "quota_exceeded", message: "chunked response exceeds quota") }
                if size == 0 {
                    guard data.count - offset <= 2 else { throw DGPluginError(code: "invalid_response", message: "response trailers are not accepted") }
                    guard data.count - offset == 2 else {
                        guard !endOfStream else { throw DGPluginError(code: "invalid_response", message: "truncated chunk terminator") }
                        return nil
                    }
                    guard data[offset] == 13, data[offset + 1] == 10 else { throw DGPluginError(code: "invalid_response", message: "invalid chunk terminator") }
                    return result
                }
                guard data.count - offset >= size + 2 else {
                    guard !endOfStream else { throw DGPluginError(code: "invalid_response", message: "truncated response chunk") }
                    return nil
                }
                result.append(data[offset ..< offset + size])
                offset += size
                guard data[offset] == 13, data[offset + 1] == 10 else { throw DGPluginError(code: "invalid_response", message: "invalid chunk delimiter") }
                offset += 2
                self.offset = offset
                chunks += 1
            }
            return nil
        }
    }
}

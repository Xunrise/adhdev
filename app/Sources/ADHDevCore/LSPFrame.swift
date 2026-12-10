import Foundation

/// JSON-RPC over stdio: `Content-Length: N\r\n\r\n` then N bytes of UTF-8.
public enum LSPFrame {
    public static func encode(_ body: Data) -> Data {
        Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
    }

    /// Collects bytes as they arrive and hands out each complete message once. A message may be split across reads,
    /// and one read may hold several.
    public struct Decoder: Sendable {
        private var buffer = Data()
        public init() {}

        public mutating func feed(_ data: Data) -> [Data] {
            buffer.append(data)
            var out: [Data] = []
            let separator = Data("\r\n\r\n".utf8)
            while let headerEnd = buffer.range(of: separator) {
                let header = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
                let length = header.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) }
                // A header without a usable length can't be resynchronised: drop what we have.
                guard let length, length >= 0 else { buffer.removeAll(); break }
                let bodyStart = headerEnd.upperBound
                guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= length else { break }
                let bodyEnd = buffer.index(bodyStart, offsetBy: length)
                out.append(Data(buffer[bodyStart..<bodyEnd]))
                buffer = Data(buffer[bodyEnd...])
            }
            return out
        }
    }
}

import Foundation
import Network

public enum IMAPError: Error, CustomStringConvertible, Sendable {
    case connection(String)
    case command(String, String)
    case closed

    public var description: String {
        switch self {
        case .connection(let m): return "IMAP connection failed: \(m)"
        case .command(let cmd, let resp): return "IMAP \(cmd) failed: \(resp)"
        case .closed: return "IMAP connection closed unexpectedly"
        }
    }
}

private final class ResumeFlag: @unchecked Sendable {
    var value = false
}

/// Minimal IMAP4rev1 client over TLS (Network.framework): LOGIN, SELECT, UID SEARCH/FETCH/MOVE, LIST.
public final class IMAPClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "pulse.imap")
    private var buffer = Data()
    private var tagCounter = 0

    public init(host: String, port: UInt16 = 993) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tls)
    }

    public func connect() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // The handler only ever runs on `queue` (serial), so this flag needs no further locking.
            let resumed = ResumeFlag()
            connection.stateUpdateHandler = { state in
                guard !resumed.value else { return }
                switch state {
                case .ready: resumed.value = true; cont.resume()
                case .failed(let e): resumed.value = true; cont.resume(throwing: IMAPError.connection(e.localizedDescription))
                case .cancelled: resumed.value = true; cont.resume(throwing: IMAPError.closed)
                case .waiting(let e): resumed.value = true; cont.resume(throwing: IMAPError.connection(e.localizedDescription))
                default: break
                }
            }
            connection.start(queue: queue)
        }
        _ = try await readLine() // server greeting
    }

    public func close() {
        connection.cancel()
    }

    private func receiveMore() async throws {
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                if let e = error { cont.resume(throwing: IMAPError.connection(e.localizedDescription)); return }
                if let d = data, !d.isEmpty { cont.resume(returning: d); return }
                if isComplete { cont.resume(throwing: IMAPError.closed); return }
                cont.resume(returning: Data())
            }
        }
        buffer.append(chunk)
    }

    private func readLine() async throws -> Data {
        let crlf = Data([13, 10])
        while true {
            if let r = buffer.range(of: crlf) {
                let line = buffer.subdata(in: buffer.startIndex..<r.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return line
            }
            try await receiveMore()
        }
    }

    private func readBytes(_ count: Int) async throws -> Data {
        while buffer.count < count { try await receiveMore() }
        let out = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(out)
    }

    private func send(_ string: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data((string + "\r\n").utf8), completion: .contentProcessed { error in
                if let e = error { cont.resume(throwing: IMAPError.connection(e.localizedDescription)) } else { cont.resume() }
            })
        }
    }

    public struct Response {
        public var lines: [String] = []
        public var literals: [Data] = []
    }

    /// Sends a tagged command and collects untagged lines and literals until the tagged completion.
    @discardableResult
    public func command(_ cmd: String, redactedForErrors: String? = nil) async throws -> Response {
        tagCounter += 1
        let tag = "P\(tagCounter)"
        try await send("\(tag) \(cmd)")
        var resp = Response()
        while true {
            let first = try await readLine()
            var line = Self.decode(first)
            // A logical line may carry one or more literals: "... {123}" CRLF <123 bytes> rest-of-line
            while let n = Self.literalLength(line) {
                let literal = try await readBytes(n)
                resp.literals.append(literal)
                let rest = try await readLine()
                line += " <literal> " + Self.decode(rest)
            }
            if line.hasPrefix(tag + " ") {
                let status = line.dropFirst(tag.count + 1)
                if status.hasPrefix("OK") { return resp }
                throw IMAPError.command(redactedForErrors ?? String(cmd.prefix(40)), String(status))
            }
            resp.lines.append(line)
        }
    }

    static func decode(_ d: Data) -> String {
        String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
    }

    static func literalLength(_ line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
        return Int(line[line.index(after: open)..<line.index(before: line.endIndex)])
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public func login(user: String, password: String) async throws {
        try await command("LOGIN \(Self.quote(user)) \(Self.quote(password))", redactedForErrors: "LOGIN")
    }

    public func select(_ mailbox: String) async throws {
        try await command("SELECT \(Self.quote(mailbox))")
    }

    public func uidSearch(_ criteria: String) async throws -> [Int] {
        let r = try await command("UID SEARCH \(criteria)")
        return r.lines.filter { $0.hasPrefix("* SEARCH") }
            .flatMap { $0.dropFirst("* SEARCH".count).split(separator: " ").compactMap { Int($0) } }
    }

    public func fetchRaw(uid: Int) async throws -> Data? {
        let r = try await command("UID FETCH \(uid) (BODY.PEEK[])")
        return r.literals.max(by: { $0.count < $1.count })
    }

    /// Finds the special-use \Trash mailbox (Gmail localises its name).
    public func trashMailbox() async throws -> String {
        let r = try await command("LIST \"\" \"*\"")
        for line in r.lines where line.contains("\\Trash") {
            if let last = line.range(of: "\"[^\"]+\"$", options: .regularExpression) {
                return String(line[last]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return "[Gmail]/Trash"
    }

    public func move(uid: Int, to mailbox: String) async throws {
        do {
            try await command("UID MOVE \(uid) \(Self.quote(mailbox))")
        } catch {
            // Servers without MOVE: copy + flag deleted + expunge that UID.
            try await command("UID COPY \(uid) \(Self.quote(mailbox))")
            try await command("UID STORE \(uid) +FLAGS (\\Deleted)")
            _ = try? await command("UID EXPUNGE \(uid)")
        }
    }

    public func logout() async {
        _ = try? await command("LOGOUT")
        close()
    }
}

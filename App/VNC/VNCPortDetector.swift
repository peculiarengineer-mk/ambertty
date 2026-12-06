import Foundation
import SSHKit

/// Detects listening VNC TCP ports (`5900...5910`) on a remote host over an active SSH connection.
enum VNCPortDetector: Sendable {
    static let defaultPortRange: ClosedRange<UInt16> = 5900...5910

    private static let nonListenStates: Set<String> = [
        "ESTABLISHED",
        "TIME_WAIT",
        "CLOSE_WAIT",
        "FIN_WAIT1",
        "FIN_WAIT2",
        "FIN_WAIT_1",
        "FIN_WAIT_2",
        "SYN_SENT",
        "SYN_RECV",
        "LAST_ACK",
        "CLOSING",
    ]

    /// Parses listening TCP ports in `5900...5910` from `ss -tln`, `netstat -tln`, or
    /// `lsof -nP -iTCP -sTCP:LISTEN` output, returning them sorted ascending and deduplicated.
    static func parseListeningPorts(from output: String) -> [UInt16] {
        var found = Set<UInt16>()

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { continue }

            // Skip connections explicitly in a non-listening state.
            if tokens.contains(where: { nonListenStates.contains($0.uppercased()) }) {
                continue
            }

            for token in tokens {
                if let port = extractPort(from: token), defaultPortRange.contains(port) {
                    found.insert(port)
                }
            }
        }

        return found.sorted()
    }

    /// Runs a single lightweight non-blocking command on `connection` to discover listening VNC ports.
    static func detectListeningVNCPorts(on connection: SSHConnection) async -> [UInt16] {
        let command = "(ss -tln 2>/dev/null || netstat -tln 2>/dev/null || lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null) | head -n 200"
        do {
            let result = try await connection.exec(command, timeout: .seconds(5))
            return parseListeningPorts(from: result.stdout)
        } catch {
            return []
        }
    }

    // MARK: - Helpers

    /// Extracts a port number from an endpoint token such as `127.0.0.1:5900`, `[::1]:5901`,
    /// `*:5902`, `:::5903`, `0.0.0.0:5900`, or macOS `127.0.0.1.5900` / `*.5900`.
    private static func extractPort(from rawToken: String) -> UInt16? {
        let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "(),;"))
        guard !token.isEmpty else { return nil }

        // Prefer colon-delimited host:port (ss, Linux netstat, lsof, IPv6 [::]:5900).
        if let colonIndex = token.lastIndex(of: ":") {
            let portPart = token[token.index(after: colonIndex)...]
            if !portPart.isEmpty, portPart.allSatisfy(\.isNumber), let port = UInt16(portPart) {
                return port
            }
        }

        // Fallback for BSD/macOS netstat format (e.g., `127.0.0.1.5900` or `*.5900`).
        if let dotIndex = token.lastIndex(of: ".") {
            let prefix = token[..<dotIndex]
            let portPart = token[token.index(after: dotIndex)...]
            if !prefix.isEmpty,
               !portPart.isEmpty,
               portPart.allSatisfy(\.isNumber),
               let port = UInt16(portPart) {
                return port
            }
        }

        return nil
    }
}

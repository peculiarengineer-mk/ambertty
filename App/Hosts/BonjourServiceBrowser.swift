import Foundation
import Network
import Observation

/// Bonjour service types discovered by AmberTTY on the local network.
enum BonjourServiceKind: String, Sendable, Equatable, CaseIterable {
    case ssh = "_ssh._tcp"
    case vnc = "_rfb._tcp"

    var serviceType: String { rawValue }

    var defaultPort: UInt16 {
        switch self {
        case .ssh: 22
        case .vnc: 5900
        }
    }
}

/// Normalized local-network service record discovered via Bonjour (`_ssh._tcp` or `_rfb._tcp`).
struct DiscoveredLANHost: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let serviceName: String
    let serviceType: String
    let domain: String
    var suggestedHostname: String
    var port: UInt16

    var endpointSummary: String {
        "\(suggestedHostname):\(port)"
    }
}

/// Sendable value snapshot of a Bonjour service endpoint discovered by `NWBrowser`.
struct BonjourDiscoveredEndpoint: Equatable, Hashable, Sendable {
    let name: String
    let type: String
    let domain: String
    let txtHost: String?
    let txtPort: UInt16?

    init(
        name: String,
        type: String,
        domain: String = "local.",
        txtHost: String? = nil,
        txtPort: UInt16? = nil
    ) {
        self.name = name
        self.type = type
        self.domain = domain
        self.txtHost = txtHost
        self.txtPort = txtPort
    }
}

/// Lifecycle events emitted by a `BonjourBrowseDriving` transport implementation.
enum BonjourBrowseStateEvent: Equatable, Sendable {
    case ready
    case waitingPolicyDenied
    case waiting(String)
    case failedPolicyDenied
    case failed(String)
    case cancelled
}

/// Transport seam wrapping `Network.NWBrowser` so discovery behavior is deterministically unit-testable.
protocol BonjourBrowseDriving: AnyObject {
    @MainActor
    func start(
        serviceType: String,
        onStateChange: @escaping @MainActor (BonjourBrowseStateEvent) -> Void,
        onResultsChange: @escaping @MainActor ([BonjourDiscoveredEndpoint]) -> Void
    )

    @MainActor
    func stop()
}

/// Production `Network.NWBrowser` driver for Bonjour service discovery.
final class NWBonjourBrowseDriver: BonjourBrowseDriving {
    private var browser: NWBrowser?

    @MainActor
    func start(
        serviceType: String,
        onStateChange: @escaping @MainActor (BonjourBrowseStateEvent) -> Void,
        onResultsChange: @escaping @MainActor ([BonjourDiscoveredEndpoint]) -> Void
    ) {
        stop()

        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let nwBrowser = NWBrowser(
            for: .bonjour(type: serviceType, domain: nil),
            using: parameters
        )

        nwBrowser.stateUpdateHandler = { state in
            let event = Self.mapBrowserState(state)
            Task { @MainActor in
                onStateChange(event)
            }
        }

        nwBrowser.browseResultsChangedHandler = { results, _ in
            let snapshots = Self.extractEndpoints(from: results)
            Task { @MainActor in
                onResultsChange(snapshots)
            }
        }

        browser = nwBrowser
        nwBrowser.start(queue: .main)
    }

    @MainActor
    func stop() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
    }

    deinit {
        browser?.cancel()
    }

    private nonisolated static func mapBrowserState(_ state: NWBrowser.State) -> BonjourBrowseStateEvent {
        switch state {
        case .ready:
            return .ready
        case .waiting(let error):
            if BonjourServiceBrowser.isPolicyDenied(error) {
                return .waitingPolicyDenied
            }
            return .waiting(error.localizedDescription)
        case .failed(let error):
            if BonjourServiceBrowser.isPolicyDenied(error) {
                return .failedPolicyDenied
            }
            return .failed(error.localizedDescription)
        case .cancelled:
            return .cancelled
        case .setup:
            return .ready
        @unknown default:
            return .ready
        }
    }

    private nonisolated static func extractEndpoints(from results: Set<NWBrowser.Result>) -> [BonjourDiscoveredEndpoint] {
        var endpoints: [BonjourDiscoveredEndpoint] = []
        endpoints.reserveCapacity(results.count)

        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else {
                continue
            }
            var txtHost: String?
            var txtPort: UInt16?
            if case let .bonjour(txtRecord) = result.metadata {
                let dict = txtRecord.dictionary
                if let rawHost = dict["hostname"] ?? dict["host"] {
                    txtHost = BonjourServiceBrowser.normalizeResolvedHostname(rawHost)
                }
                if let rawPort = dict["port"],
                   let parsed = UInt16(rawPort.trimmingCharacters(in: .whitespacesAndNewlines)),
                   parsed > 0 {
                    txtPort = parsed
                }
            }
            endpoints.append(
                BonjourDiscoveredEndpoint(
                    name: name,
                    type: type,
                    domain: domain,
                    txtHost: txtHost,
                    txtPort: txtPort
                )
            )
        }
        return endpoints
    }
}

/// On-demand Bonjour (`_ssh._tcp` / `_rfb._tcp`) local-network browser.
///
/// Never starts browsing in `init`, ensuring cold launch and opening forms never trigger an unprompted
/// iOS Local Network privacy alert until the user explicitly taps scan/discover.
@MainActor @Observable
final class BonjourServiceBrowser {
    enum Status: Equatable, Sendable {
        case idle
        case scanning
        case stopped
        case permissionDenied
        case failed(String)
    }

    /// `kDNSServiceErr_PolicyDenied` (`-65570`) reported by `mDNSResponder` when Local Network access is denied.
    nonisolated static let policyDeniedDNSErrorCode: Int32 = -65570

    private nonisolated static let strippedQuotes: Set<UnicodeScalar> = [
        "'", "\"", "`",
        "\u{2018}", "\u{2019}", "\u{02BC}",
        "\u{201C}", "\u{201D}",
    ]

    let serviceType: String
    let defaultPort: UInt16
    private(set) var status: Status = .idle
    private(set) var discoveredHosts: [DiscoveredLANHost] = []

    @ObservationIgnored private let driverFactory: @MainActor () -> any BonjourBrowseDriving
    @ObservationIgnored private var activeDriver: (any BonjourBrowseDriving)?
    @ObservationIgnored private var generation: UInt64 = 0

    var isScanning: Bool {
        status == .scanning
    }

    convenience init(
        kind: BonjourServiceKind,
        driverFactory: @escaping @MainActor () -> any BonjourBrowseDriving = { NWBonjourBrowseDriver() }
    ) {
        self.init(
            serviceType: kind.serviceType,
            defaultPort: kind.defaultPort,
            driverFactory: driverFactory
        )
    }

    init(
        serviceType: String,
        defaultPort: UInt16 = 22,
        driverFactory: @escaping @MainActor () -> any BonjourBrowseDriving = { NWBonjourBrowseDriver() }
    ) {
        self.serviceType = serviceType
        self.defaultPort = defaultPort
        self.driverFactory = driverFactory
    }

    /// Explicitly begins browsing the local network for `serviceType`.
    func start() {
        guard status != .scanning else { return }
        activeDriver?.stop()
        generation &+= 1
        let activeGeneration = generation
        status = .scanning

        let driver = driverFactory()
        activeDriver = driver
        driver.start(
            serviceType: serviceType,
            onStateChange: { [weak self] event in
                guard let self, self.generation == activeGeneration else { return }
                self.handleStateEvent(event)
            },
            onResultsChange: { [weak self] endpoints in
                guard let self, self.generation == activeGeneration else { return }
                self.discoveredHosts = Self.normalizeEndpoints(
                    endpoints,
                    defaultPort: self.defaultPort
                )
            }
        )
    }

    /// Cancels any active `NWBrowser` without clearing already-discovered items.
    func stop() {
        generation &+= 1
        activeDriver?.stop()
        activeDriver = nil
        if status == .scanning {
            status = .stopped
        }
    }

    private func handleStateEvent(_ event: BonjourBrowseStateEvent) {
        switch event {
        case .ready, .waiting:
            if status != .permissionDenied {
                status = .scanning
            }
        case .waitingPolicyDenied, .failedPolicyDenied:
            activeDriver?.stop()
            activeDriver = nil
            status = .permissionDenied
        case .failed(let message):
            activeDriver?.stop()
            activeDriver = nil
            status = .failed(message)
        case .cancelled:
            if status == .scanning {
                status = .stopped
            }
        }
    }

    // MARK: - Pure Normalization & Sanitization Helpers

    /// Checks whether an `NWError` represents iOS/macOS Local Network privacy policy denial (`-65570`).
    nonisolated static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let dnsCode) = error {
            return Int32(dnsCode) == policyDeniedDNSErrorCode
        }
        return false
    }

    /// Cleans a raw Bonjour service instance name for human display (e.g. stripping trailing Avahi `[aa:bb:cc:dd:ee:ff]` MAC suffixes).
    nonisolated static func cleanServiceDisplayName(_ rawName: String) -> String {
        let trimmed = stripTrailingAvahiMAC(from: rawName.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Local Host" : trimmed
    }

    /// Converts a Bonjour service instance name into a valid single-label `.local` mDNS hostname
    /// (e.g. `"Keith's Mac mini"` -> `"Keiths-Mac-mini.local"`).
    nonisolated static func sanitizeHostname(_ rawName: String, domain: String = "local") -> String {
        var working = stripTrailingAvahiMAC(from: rawName.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip trailing `.local.` or `.local` so an already-suffixed service name never becomes `.local.local`.
        while working.hasSuffix(".") {
            working.removeLast()
        }
        if working.lowercased().hasSuffix(".local") {
            working.removeLast(".local".count)
        }

        // Remove straight and typographic apostrophes/quotes without turning them into hyphens
        // ("Keith's" / "Keith’s" -> "Keiths").
        var unquoted = String.UnicodeScalarView()
        unquoted.reserveCapacity(working.unicodeScalars.count)
        for scalar in working.unicodeScalars where !strippedQuotes.contains(scalar) {
            unquoted.append(scalar)
        }

        // Fold Latin diacritics (e.g. "Café" -> "Cafe") using a deterministic POSIX locale.
        let folded = String(unquoted).folding(
            options: [.diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        // Keep ASCII letters and digits; collapse runs of any other characters into a single `-`.
        var labelChars: [Character] = []
        labelChars.reserveCapacity(folded.count)
        var previousWasHyphen = true // prevents leading hyphens

        for scalar in folded.unicodeScalars {
            let isASCIIAlphaNumeric =
                (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            if isASCIIAlphaNumeric {
                labelChars.append(Character(scalar))
                previousWasHyphen = false
            } else if !previousWasHyphen {
                labelChars.append("-")
                previousWasHyphen = true
            }
        }

        while labelChars.last == "-" {
            labelChars.removeLast()
        }

        // Enforce RFC 1035 63-octet label limit.
        if labelChars.count > 63 {
            labelChars = Array(labelChars.prefix(63))
            while labelChars.last == "-" {
                labelChars.removeLast()
            }
        }

        let cleanLabel = labelChars.isEmpty ? "host" : String(labelChars)
        let cleanDomain = normalizedDomainSuffix(domain)
        return "\(cleanLabel).\(cleanDomain)"
    }

    /// Normalizes a resolved DNS/mDNS target hostname (stripping trailing root dots and rejecting whitespace).
    nonisolated static func normalizeResolvedHostname(_ rawHost: String) -> String? {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              !trimmed.contains(where: { $0.isNewline || $0 == "\0" }) else {
            return nil
        }
        return trimmed
    }

    /// Deduplicates multi-interface Bonjour browse results and normalizes them into sorted `DiscoveredLANHost` records.
    nonisolated static func normalizeEndpoints(
        _ endpoints: [BonjourDiscoveredEndpoint],
        defaultPort: UInt16
    ) -> [DiscoveredLANHost] {
        var byKey: [String: DiscoveredLANHost] = [:]
        byKey.reserveCapacity(endpoints.count)

        for endpoint in endpoints {
            let trimmedRawName = endpoint.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRawName.isEmpty else { continue }

            let displayName = cleanServiceDisplayName(trimmedRawName)
            let domainSuffix = normalizedDomainSuffix(endpoint.domain)
            let dedupeID = "\(displayName.lowercased())|\(endpoint.type.lowercased())|\(domainSuffix.lowercased())"

            let resolvedTXTHost = endpoint.txtHost.flatMap(normalizeResolvedHostname)
            let hostname = resolvedTXTHost ?? sanitizeHostname(trimmedRawName, domain: domainSuffix)
            let resolvedPort = (endpoint.txtPort.flatMap { $0 > 0 ? $0 : nil }) ?? defaultPort

            let candidate = DiscoveredLANHost(
                id: dedupeID,
                serviceName: displayName,
                serviceType: endpoint.type,
                domain: endpoint.domain.isEmpty ? "local." : endpoint.domain,
                suggestedHostname: hostname,
                port: resolvedPort
            )

            if let existing = byKey[dedupeID] {
                // Prefer entries carrying explicit TXT host/port metadata if one interface reported it.
                if resolvedTXTHost != nil || endpoint.txtPort != nil {
                    byKey[dedupeID] = candidate
                } else {
                    _ = existing
                }
            } else {
                byKey[dedupeID] = candidate
            }
        }

        return byKey.values.sorted { lhs, rhs in
            let cmp = lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private nonisolated static func normalizedDomainSuffix(_ rawDomain: String) -> String {
        var trimmed = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        while trimmed.hasPrefix(".") {
            trimmed.removeFirst()
        }
        if trimmed.isEmpty {
            return "local"
        }
        return trimmed.contains(where: \.isWhitespace) ? "local" : trimmed
    }

    /// Strips a trailing ` [00:11:22:33:44:55]` MAC suffix commonly appended by Linux `avahi-daemon`.
    private nonisolated static func stripTrailingAvahiMAC(from text: String) -> String {
        guard text.hasSuffix("]"),
              let openBracket = text.lastIndex(of: "[") else {
            return text
        }
        let inside = text[text.index(after: openBracket)..<text.index(before: text.endIndex)]
        let parts = inside.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6,
              parts.allSatisfy({ part in
                  part.count == 2 && part.unicodeScalars.allSatisfy { scalar in
                      (scalar.value >= 0x30 && scalar.value <= 0x39)
                          || (scalar.value >= 0x41 && scalar.value <= 0x46)
                          || (scalar.value >= 0x61 && scalar.value <= 0x66)
                  }
              }) else {
            return text
        }
        let prefix = text[..<openBracket].trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty ? text : prefix
    }
}

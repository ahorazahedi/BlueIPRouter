import BlueIPRouterCore
import Darwin
import Foundation
import Network
import SwiftUI

// MARK: - Native RFC 5389 STUN (UDP) Leak Probe

struct STUNResult: Sendable {
    var server: String
    var mappedIP: String?
    var mappedPort: UInt16?
    var latencyMs: Double?
    var error: String?
}

struct WhoisLookupResult: Sendable {
    var query: String
    var resolvedIPs: [String]
    var ptr: String?
    var identity: IPIdentity?
    var whoisSummary: [String]
    var rawWhois: String
}

enum LeakProbes {
    /// Sends a minimal RFC 5389 STUN Binding Request over UDP and parses XOR-MAPPED-ADDRESS / MAPPED-ADDRESS.
    static func stunProbe(host: String = "stun.cloudflare.com", port: UInt16 = 3478, timeout: Double = 5) async -> STUNResult {
        let serverLabel = "\(host):\(port)"
        let magicCookie: UInt32 = 0x2112A442
        var txID = [UInt8](repeating: 0, count: 12)
        for i in 0..<12 { txID[i] = UInt8.random(in: 0...255) }

        // 20-byte STUN Binding Request header: Type=0x0001, Length=0x0000, MagicCookie, 12-byte TxID
        var req = Data([
            0x00, 0x01, 0x00, 0x00,
            0x21, 0x12, 0xA4, 0x42
        ])
        req.append(contentsOf: txID)
        let packet = req

        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        let queue = DispatchQueue(label: "blueiprouter.stun")
        let start = Date()

        return await withCheckedContinuation { cont in
            let lock = NSLock()
            nonisolated(unsafe) var finished = false
            func finish(_ r: STUNResult) {
                lock.lock()
                let first = !finished
                finished = true
                lock.unlock()
                if first {
                    conn.cancel()
                    cont.resume(returning: r)
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: packet, completion: .contentProcessed { err in
                        if let err {
                            finish(STUNResult(server: serverLabel, error: Probes.friendly(err)))
                            return
                        }
                        conn.receiveMessage { data, _, _, rErr in
                            let ms = Date().timeIntervalSince(start) * 1000
                            if let rErr {
                                finish(STUNResult(server: serverLabel, error: Probes.friendly(rErr)))
                                return
                            }
                            guard let data, let parsed = parseSTUNBindingResponse(data, magicCookie: magicCookie) else {
                                finish(STUNResult(server: serverLabel, error: L10n.tr("Invalid STUN response")))
                                return
                            }
                            finish(STUNResult(server: serverLabel, mappedIP: parsed.ip, mappedPort: parsed.port, latencyMs: ms))
                        }
                    })
                case .failed(let err), .waiting(let err):
                    finish(STUNResult(server: serverLabel, error: Probes.friendly(err)))
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(STUNResult(server: serverLabel, error: L10n.tr("STUN request timed out (UDP may be blocked)")))
            }
        }
    }

    private static func parseSTUNBindingResponse(_ data: Data, magicCookie: UInt32) -> (ip: String, port: UInt16)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 20, bytes[0] == 0x01, bytes[1] == 0x01 else { return nil }
        let msgLen = Int(bytes[2]) << 8 | Int(bytes[3])
        let end = min(bytes.count, 20 + msgLen)
        var offset = 20

        var fallbackMapped: (String, UInt16)?
        while offset + 4 <= end {
            let attrType = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
            let attrLen = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let valStart = offset + 4
            guard valStart + attrLen <= end else { break }

            // 0x0020 = XOR-MAPPED-ADDRESS, 0x0001 = MAPPED-ADDRESS
            if (attrType == 0x0020 || attrType == 0x0001), attrLen >= 8 {
                let family = bytes[valStart + 1]
                if family == 0x01 { // IPv4
                    var rawPort = UInt16(bytes[valStart + 2]) << 8 | UInt16(bytes[valStart + 3])
                    var b0 = bytes[valStart + 4]
                    var b1 = bytes[valStart + 5]
                    var b2 = bytes[valStart + 6]
                    var b3 = bytes[valStart + 7]
                    if attrType == 0x0020 {
                        rawPort ^= UInt16((magicCookie >> 16) & 0xFFFF)
                        b0 ^= UInt8((magicCookie >> 24) & 0xFF)
                        b1 ^= UInt8((magicCookie >> 16) & 0xFF)
                        b2 ^= UInt8((magicCookie >> 8) & 0xFF)
                        b3 ^= UInt8(magicCookie & 0xFF)
                        return ("\(b0).\(b1).\(b2).\(b3)", rawPort)
                    } else {
                        fallbackMapped = ("\(b0).\(b1).\(b2).\(b3)", rawPort)
                    }
                }
            }
            let padded = (attrLen + 3) & ~3
            offset = valStart + padded
        }
        return fallbackMapped
    }

    static func reverseDNS(ip: String) -> String? {
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sin.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &sin.sin_addr) == 1 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let st = withUnsafePointer(to: &sin) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
                getnameinfo(ptr, socklen_t(MemoryLayout<sockaddr_in>.size), &buf, socklen_t(buf.count), nil, 0, NI_NAMEREQD)
            }
        }
        return st == 0 ? String(cString: buf) : nil
    }

    static func whoisLookup(query: String, preferredGeo: GeoProvider) async -> WhoisLookupResult {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetIP: String?
        var resolved: [String] = []

        if IPv4.isValid(cleaned) || Validation.isIPv6(cleaned) {
            targetIP = cleaned
            resolved = [cleaned]
        } else {
            resolved = Resolver.resolve(cleaned, timeout: 4) ?? []
            targetIP = resolved.first
        }

        async let geoTask: IPIdentity? = {
            guard let ip = targetIP else { return nil }
            return await Probes.geolocate(ip, preferred: preferredGeo)
        }()

        let ptr = targetIP.flatMap { IPv4.isValid($0) ? reverseDNS(ip: $0) : nil }
        let whoisTarget = targetIP ?? cleaned
        // A target starting with "-" would be read by whois as an option (e.g. -h otherhost), so never pass it.
        let whoisOut = whoisTarget.hasPrefix("-") ? "" : Shell.run("/usr/bin/whois", [whoisTarget], timeout: 8).stdout

        // Extract concise key fields from raw whois
        let interestingPrefixes = [
            "OrgName:", "org-name:", "Organization:", "netname:", "NetName:",
            "CIDR:", "inetnum:", "Country:", "country:", "OriginAS:", "origin:",
            "Registrar:", "Creation Date:", "Registry Expiry Date:"
        ]
        var summary: [String] = []
        var seenKeys = Set<String>()
        for line in whoisOut.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("%"), !trimmed.hasPrefix("#") else { continue }
            for p in interestingPrefixes {
                if trimmed.lowercased().hasPrefix(p.lowercased()) {
                    let key = p.lowercased()
                    if !seenKeys.contains(key) {
                        seenKeys.insert(key)
                        summary.append(trimmed)
                    }
                    break
                }
            }
        }

        let identity = await geoTask
        return WhoisLookupResult(
            query: cleaned,
            resolvedIPs: resolved,
            ptr: ptr,
            identity: identity,
            whoisSummary: summary,
            rawWhois: whoisOut
        )
    }
}

// MARK: - Leak Check & Lookup View

struct LeakCheckView: View {
    @Environment(AppModel.self) private var model

    @State private var running = false
    @State private var defaultIP: PublicIPResult?
    @State private var directIP: PublicIPResult?
    @State private var defaultPTR: String?
    @State private var stunResult: STUNResult?
    @State private var dnsLeak: DNSLeakResult?
    @State private var dnsLeakError: String?

    // WHOIS / Lookup state
    @State private var lookupQuery = ""
    @State private var lookingUp = false
    @State private var lookupResult: WhoisLookupResult?
    @State private var showRawWhois = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    title: L10n.tr("Leak Check & Lookup"),
                    subtitle: L10n.tr("Test IPv4/IPv6, STUN (WebRTC UDP), and DNS leaks, plus WHOIS / ASN lookup")
                ) {
                    Button {
                        Task { await runFullCheck() }
                    } label: {
                        if running {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L10n.tr("Run Full Check"), systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(running)
                }

                if defaultIP != nil || stunResult != nil || dnsLeak != nil {
                    verdictBanner
                }

                ipLeakCard
                stunCard
                dnsLeakCard
                whoisCard
            }
            .padding(24)
        }
    }

    // MARK: - Leak Verdict Logic

    private var hasIPv6Leak: Bool {
        guard model.fullTunnel != nil else { return false }
        guard let d4 = defaultIP?.v4, let d6 = defaultIP?.v6 else { return false }
        if let c4 = d4.country, let c6 = d6.country, c4 != c6 { return true }
        if let directV6 = directIP?.v6?.ip, directV6 == d6.ip { return true }
        return false
    }

    private static func sameSlash24(_ a: String, _ b: String) -> Bool {
        let pa = a.split(separator: ".")
        let pb = b.split(separator: ".")
        return pa.count == 4 && pb.count == 4 && pa[0] == pb[0] && pa[1] == pb[1] && pa[2] == pb[2]
    }

    private var stunMatchesPool: Bool {
        guard let stunIP = stunResult?.mappedIP, let defV4 = defaultIP?.v4?.ip else { return false }
        return stunIP == defV4 || Self.sameSlash24(stunIP, defV4)
    }

    private var hasSTUNLeak: Bool {
        guard let stunIP = stunResult?.mappedIP else { return false }
        if let directV4 = directIP?.v4?.ip, model.fullTunnel != nil,
           (stunIP == directV4 || Self.sameSlash24(stunIP, directV4)),
           !stunMatchesPool {
            return true
        }
        if defaultIP?.v4?.ip != nil, !stunMatchesPool {
            return true
        }
        return false
    }

    private var hasDNSLeak: Bool {
        guard let c = dnsLeak?.conclusion else { return false }
        return c.localizedCaseInsensitiveContains("leak") && !c.localizedCaseInsensitiveContains("not leak")
    }

    private var verdictBanner: some View {
        let issues = [
            hasIPv6Leak ? "IPv6" : nil,
            hasSTUNLeak ? "STUN/UDP" : nil,
            hasDNSLeak ? "DNS" : nil
        ].compactMap { $0 }

        return HStack(spacing: 10) {
            Image(systemName: issues.isEmpty ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(issues.isEmpty ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(issues.isEmpty ? L10n.tr("No leaks detected") : L10n.tr("Potential leak detected: %@", issues.joined(separator: ", ")))
                    .font(.headline)
                Text(issues.isEmpty
                     ? L10n.tr("Your default IPv4, STUN UDP, and DNS lookups all appear consistent.")
                     : L10n.tr("Review the highlighted cards below to see which path bypassed your VPN tunnel."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background((issues.isEmpty ? Color.green : Color.orange).opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 1. IPv4 & IPv6 Leak Card

    private var ipLeakCard: some View {
        Card(L10n.tr("IPv4 & IPv6 Identity"), symbol: "globe",
             trailing: AnyView(
                hasIPv6Leak
                ? AnyView(Pill(text: L10n.tr("IPv6 Leak"), color: .red, symbol: "exclamationmark.octagon"))
                : AnyView(defaultIP != nil ? Pill(text: L10n.tr("Checked"), color: .green) : Pill(text: L10n.tr("Not run"), color: .secondary))
             )) {
            if let def = defaultIP {
                if let v4 = def.v4 {
                    KeyValueRow(key: L10n.tr("Public IPv4"), value: "\(v4.flag ?? "") \(v4.ip) · \(v4.location) \(v4.org ?? "")", mono: false)
                } else if let e = def.v4Error {
                    KeyValueRow(key: L10n.tr("Public IPv4"), value: e, mono: false)
                }
                if let ptr = defaultPTR {
                    KeyValueRow(key: L10n.tr("Reverse DNS (PTR)"), value: ptr, mono: true)
                }
                if let v6 = def.v6 {
                    KeyValueRow(key: L10n.tr("Public IPv6"), value: "\(v6.flag ?? "") \(v6.ip) · \(v6.location) \(v6.org ?? "")", mono: false)
                } else {
                    KeyValueRow(key: L10n.tr("Public IPv6"), value: L10n.tr("Not reachable (no IPv6 leak)"), mono: false)
                }
                if let direct = directIP, let d4 = direct.v4 {
                    Divider()
                    KeyValueRow(key: L10n.tr("Direct %@", direct.title), value: "\(d4.flag ?? "") \(d4.ip) · \(d4.location) \(d4.org ?? "")", mono: false)
                }
            } else {
                Text(L10n.tr("Click Run Full Check to inspect your public IPv4, IPv6, Reverse DNS (PTR), and compare against your direct physical interface."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 2. STUN (WebRTC UDP) Leak Card

    private var stunCard: some View {
        Card(L10n.tr("WebRTC / STUN UDP Leak Test"), symbol: "bolt.horizontal.circle",
             trailing: AnyView(
                stunResult == nil
                ? Pill(text: L10n.tr("Not run"), color: .secondary)
                : (hasSTUNLeak
                   ? Pill(text: L10n.tr("UDP Mismatch"), color: .orange, symbol: "exclamationmark.triangle")
                   : Pill(text: stunResult?.mappedIP != nil ? L10n.tr("Matches VPN") : L10n.tr("Blocked"), color: .green))
             )) {
            Text(L10n.tr("Sends a native RFC 5389 STUN Binding Request over UDP (the same mechanism WebRTC uses) to verify whether UDP traffic leaks your real IP outside the VPN."))
                .font(.callout).foregroundStyle(.secondary)

            if let stun = stunResult {
                KeyValueRow(key: L10n.tr("STUN server"), value: stun.server, mono: true)
                if let ip = stun.mappedIP {
                    let portStr = stun.mappedPort.map { ":\($0)" } ?? ""
                    let msStr = stun.latencyMs.map { String(format: " (%.0f ms)", $0) } ?? ""
                    KeyValueRow(key: L10n.tr("Mapped UDP IP"), value: "\(ip)\(portStr)\(msStr)", mono: true)
                } else if let err = stun.error {
                    Label(err, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 3. DNS Leak Card

    private var dnsLeakCard: some View {
        Card(L10n.tr("DNS Leak Test"), symbol: "drop.triangle",
             trailing: AnyView(
                dnsLeak == nil
                ? Pill(text: L10n.tr("Not run"), color: .secondary)
                : (hasDNSLeak
                   ? Pill(text: L10n.tr("DNS Leak"), color: .red, symbol: "exclamationmark.octagon")
                   : Pill(text: L10n.tr("No DNS Leak"), color: .green, symbol: "checkmark.shield"))
             )) {
            Text(L10n.tr("Resolves unique test hostnames via bash.ws to see which DNS resolvers actually handle your queries."))
                .font(.callout).foregroundStyle(.secondary)
            if let err = dnsLeakError {
                Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let leak = dnsLeak {
                ForEach(leak.servers) { s in
                    KeyValueRow(key: L10n.tr("DNS resolver"), value: "\(s.flag ?? "") \(s.ip) · \(s.country ?? "") \(s.asn ?? "")", mono: false)
                }
                if let c = leak.conclusion {
                    Label(c, systemImage: hasDNSLeak ? "exclamationmark.octagon.fill" : "checkmark.shield.fill")
                        .foregroundStyle(hasDNSLeak ? .red : .green)
                }
            }
        }
    }

    // MARK: - 4. IP / Domain WHOIS & ASN Lookup

    private var whoisCard: some View {
        Card(L10n.tr("IP / Domain Lookup & WHOIS"), symbol: "magnifyingglass.circle") {
            Text(L10n.tr("Inspect geolocation, ASN, Reverse DNS (PTR), and WHOIS ownership for any IP address or domain."))
                .font(.callout).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField(L10n.tr("IP or domain (e.g. 1.1.1.1 or example.com)"), text: $lookupQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit { Task { await runLookup() } }

                Button {
                    Task { await runLookup() }
                } label: {
                    if lookingUp {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(L10n.tr("Lookup"), systemImage: "magnifyingglass")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(lookingUp || lookupQuery.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let res = lookupResult {
                Divider()
                if !res.resolvedIPs.isEmpty {
                    KeyValueRow(key: L10n.tr("Resolved IP(s)"), value: res.resolvedIPs.joined(separator: ", "), mono: true)
                }
                if let ptr = res.ptr {
                    KeyValueRow(key: L10n.tr("Reverse DNS (PTR)"), value: ptr, mono: true)
                }
                if let id = res.identity {
                    KeyValueRow(key: L10n.tr("Location & ISP"), value: "\(id.flag ?? "") \(id.location) · \(id.org ?? "")", mono: false)
                    if let tz = id.timezone {
                        KeyValueRow(key: L10n.tr("Timezone"), value: tz, mono: false)
                    }
                }
                if !res.whoisSummary.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("WHOIS Summary")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(res.whoisSummary, id: \.self) { line in
                            Text(line).font(.caption.monospaced())
                        }
                    }
                    .padding(.top, 4)
                }
                HStack {
                    Toggle(L10n.tr("Show raw WHOIS"), isOn: $showRawWhois)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                }
                if showRawWhois && !res.rawWhois.isEmpty {
                    ScrollView {
                        Text(res.rawWhois)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 150)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - Actions

    private func runFullCheck() async {
        running = true
        dnsLeakError = nil

        let preferredGeo = model.workspace.settings.geoProvider
        let hasTunnel = model.fullTunnel != nil
        let interfaces = await Probes.availableInterfaces()
        let directIf = interfaces.first(where: { $0.type == .wifi || $0.type == .wiredEthernet })
        let directTitle = directIf.map { model.displayName($0.name) } ?? ""

        async let defProbe = Probes.probePath(id: "default", title: L10n.tr("Default Path"), interface: nil)
        async let dirProbe: (PublicIPResult, [String])? = {
            guard let directIf, hasTunnel else { return nil }
            return await Probes.probePath(id: directIf.name, title: directTitle, interface: directIf)
        }()
        async let stunTask = LeakProbes.stunProbe()
        async let dnsTask: Result<DNSLeakResult, Error> = {
            do { return .success(try await Probes.dnsLeakTest()) }
            catch { return .failure(error) }
        }()

        var (defRes, _) = await defProbe
        if let v4 = defRes.v4?.ip {
            defRes.v4 = await Probes.geolocate(v4, preferred: preferredGeo) ?? defRes.v4
            defaultPTR = await Task.detached { LeakProbes.reverseDNS(ip: v4) }.value
        } else {
            defaultPTR = nil
        }
        if let v6 = defRes.v6?.ip {
            defRes.v6 = await Probes.geolocate(v6, preferred: preferredGeo) ?? defRes.v6
        }
        defaultIP = defRes

        if var (dirRes, _) = await dirProbe {
            if let v4 = dirRes.v4?.ip {
                dirRes.v4 = await Probes.geolocate(v4, preferred: preferredGeo) ?? dirRes.v4
            }
            directIP = dirRes
        } else {
            directIP = nil
        }

        stunResult = await stunTask
        switch await dnsTask {
        case .success(let r): dnsLeak = r
        case .failure(let e): dnsLeakError = e.localizedDescription
        }

        model.log("Leak check", ok: !hasIPv6Leak && !hasSTUNLeak && !hasDNSLeak,
                  "IPv4=\(defRes.v4?.ip ?? "none") STUN=\(stunResult?.mappedIP ?? "none")")
        running = false
    }

    private func runLookup() async {
        let q = lookupQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        lookingUp = true
        let geo = model.workspace.settings.geoProvider
        lookupResult = await Task.detached { await LeakProbes.whoisLookup(query: q, preferredGeo: geo) }.value
        lookingUp = false
    }
}

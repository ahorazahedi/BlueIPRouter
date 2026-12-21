import BlueIPRouterCore
import SwiftUI

/// A user-saved named DNS server shown as a reusable chip and dropdown option in DNSView.
struct SavedDNSServer: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var ip: String

    var displayLabel: String { "\(name) (\(ip))" }
}

enum SavedDNSStore {
    private static let key = "blueiprouter.savedDNSServers"

    static func load() -> [SavedDNSServer] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([SavedDNSServer].self, from: data) else {
            return [
                SavedDNSServer(name: "Google DNS", ip: "8.8.8.8"),
                SavedDNSServer(name: "Cloudflare", ip: "1.1.1.1")
            ]
        }
        return list
    }

    static func save(_ list: [SavedDNSServer]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// One resolver from `scutil --dns` and the path packets to it take.
struct SystemResolver: Identifiable, Hashable, Sendable {
    var id: Int
    var domain: String?
    var nameservers: [String]
    var interface: String?
    var paths: [String: String]
}

enum DNSInspector {
    static func resolvers() -> [SystemResolver] {
        let out = Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 8).stdout
        let main = out.components(separatedBy: "DNS configuration (for scoped queries)").first ?? out
        var list: [SystemResolver] = []
        for (n, block) in main.components(separatedBy: "resolver #").dropFirst().enumerated() {
            var r = SystemResolver(id: n, domain: nil, nameservers: [], interface: nil, paths: [:])
            for line in block.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                let value = t.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                if t.hasPrefix("nameserver[") { r.nameservers.append(value) }
                if t.hasPrefix("domain ") || t.hasPrefix("domain:") { r.domain = value }
                if t.hasPrefix("if_index"), let o = t.firstIndex(of: "("), let c = t.firstIndex(of: ")") {
                    r.interface = String(t[t.index(after: o)..<c])
                }
            }
            guard !r.nameservers.isEmpty else { continue }
            for ns in r.nameservers where IPv4.isValid(ns) {
                r.paths[ns] = RouteQuery.lookup(ns)?.interface
            }
            list.append(r)
        }
        return list
    }
}

struct DNSLeakResult: Sendable {
    struct Server: Identifiable, Hashable, Sendable {
        var ip: String
        var country: String?
        var countryCode: String?
        var asn: String?
        var id: String { ip }
        var flag: String? { IPIdentity(ip: ip, country: countryCode).flag }
    }
    var yourIP: Server?
    var servers: [Server]
    var conclusion: String?
}

extension Probes {
    /// The classic DNS leak test (bash.ws): resolve unique names, then ask which resolvers fetched them.
    static func dnsLeakTest() async throws -> DNSLeakResult {
        let (idData, _) = try await httpsGet(host: "bash.ws", path: "/id", interface: nil)
        let id = String(decoding: split(idData).body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy(\.isHexDigit) else { throw ProbeError.badResponse(L10n.tr("Leak test service did not return an id")) }
        await withTaskGroup(of: Void.self) { group in
            for i in 1...10 {
                group.addTask { _ = Resolver.resolve("\(i).\(id).bash.ws", timeout: 3) }
            }
        }
        let (data, _) = try await httpsGet(host: "bash.ws", path: "/dnsleak/test/\(id)?json", interface: nil, timeout: 12)
        guard let arr = try JSONSerialization.jsonObject(with: split(data).body) as? [[String: Any]] else {
            throw ProbeError.badResponse(L10n.tr("Unexpected leak test response"))
        }
        var result = DNSLeakResult(yourIP: nil, servers: [], conclusion: nil)
        for o in arr {
            let s = DNSLeakResult.Server(ip: o["ip"] as? String ?? "", country: o["country_name"] as? String,
                                         countryCode: (o["country"] as? String)?.uppercased(), asn: o["asn"] as? String)
            switch o["type"] as? String {
            case "ip": result.yourIP = s
            case "dns": result.servers.append(s)
            case "conclusion": result.conclusion = o["ip"] as? String
            default: break
            }
        }
        return result
    }
}

struct DNSView: View {
    @Environment(AppModel.self) private var model
    @State private var resolvers: [SystemResolver] = []
    @State private var savedDNS: [SavedDNSServer] = SavedDNSStore.load()

    // Quick-add DNS server form
    @State private var newDNSName = ""
    @State private var newDNSIP = ""
    @State private var dnsFormError: String?

    // Quick-add per-domain rule form
    @State private var newDomain = ""
    @State private var selectedDNSID: UUID?
    @State private var domainFormError: String?

    // Advanced editor
    @State private var editing: DomainResolver?
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: L10n.tr("DNS"), subtitle: L10n.tr("Which servers look up website names for this Mac")) {
                    Button { Task { await reload() } } label: { Label(L10n.tr("Reload"), systemImage: "arrow.clockwise") }
                }
                statusCard
                Card {
                    DisclosureGroup(L10n.tr("Advanced: saved servers and per-domain DNS"), isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 16) {
                            savedDNSCard
                            perDomainCard
                            systemCard
                        }
                        .padding(.top, 10)
                    }
                }
            }
            .padding(24)
        }
        .task {
            if selectedDNSID == nil { selectedDNSID = savedDNS.first?.id }
            await reload()
        }
        .sheet(item: $editing) { r in ResolverEditor(resolver: r, savedDNS: savedDNS).environment(model) }
    }

    private func reload() async {
        resolvers = await Task.detached { DNSInspector.resolvers() }.value
    }

    private var tunnel: String? { model.vpnEgress?.name }

    private func friendlyLabel(for ip: String) -> String {
        if let saved = savedDNS.first(where: { $0.ip == ip }) {
            return "\(saved.name) · \(saved.ip)"
        }
        return ip
    }

    // MARK: - 1. Saved DNS Servers (Rabbit-style reusable list)

    private var savedDNSCard: some View {
        Card(L10n.tr("Saved DNS servers"), symbol: "server.rack") {
            Text(L10n.tr("Save DNS servers you use often (for example an internal office DNS or Google DNS) so you can pick them from a dropdown when adding domains below."))
                .font(.callout).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField(L10n.tr("Name (e.g. Office DNS)"), text: $newDNSName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .onSubmit(addSavedDNS)
                TextField(L10n.tr("IP address (e.g. 8.8.8.8)"), text: $newDNSIP)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 190)
                    .onSubmit(addSavedDNS)
                Button(action: addSavedDNS) {
                    Label(L10n.tr("Add DNS"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(newDNSName.trimmingCharacters(in: .whitespaces).isEmpty || newDNSIP.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
            }

            if let err = dnsFormError {
                Label(err, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
            }

            // Quick-add preset buttons
            HStack(spacing: 8) {
                Text(L10n.tr("Presets:"))
                    .font(.caption).foregroundStyle(.secondary)
                presetDNSButton(name: "Google DNS", ip: "8.8.8.8")
                presetDNSButton(name: "Cloudflare", ip: "1.1.1.1")
                presetDNSButton(name: "Quad9", ip: "9.9.9.9")
                Spacer()
            }

            if !savedDNS.isEmpty {
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(savedDNS) { server in
                            HStack(spacing: 6) {
                                Image(systemName: "network")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(server.name)
                                    .font(.callout.weight(.medium))
                                Text(server.ip)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Button {
                                    removeSavedDNS(server)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L10n.tr("Remove %@", server.name))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.12))
                            .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    private func presetDNSButton(name: String, ip: String) -> some View {
        Button("\(name) (\(ip))") {
            guard !savedDNS.contains(where: { $0.ip == ip }) else { return }
            let server = SavedDNSServer(name: name, ip: ip)
            savedDNS.append(server)
            SavedDNSStore.save(savedDNS)
            if selectedDNSID == nil { selectedDNSID = server.id }
            dnsFormError = nil
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(savedDNS.contains(where: { $0.ip == ip }))
    }

    private func addSavedDNS() {
        let name = newDNSName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ip = newDNSIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { dnsFormError = L10n.tr("Enter a name for this DNS server."); return }
        guard IPv4.isValid(ip) else { dnsFormError = L10n.tr("Enter a valid IPv4 address (e.g. 8.8.8.8)."); return }
        guard !savedDNS.contains(where: { $0.ip == ip }) else { dnsFormError = "\(ip) is already saved."; return }
        let server = SavedDNSServer(name: name, ip: ip)
        savedDNS.append(server)
        SavedDNSStore.save(savedDNS)
        selectedDNSID = server.id
        newDNSName = ""
        newDNSIP = ""
        dnsFormError = nil
    }

    private func removeSavedDNS(_ server: SavedDNSServer) {
        savedDNS.removeAll { $0.id == server.id }
        SavedDNSStore.save(savedDNS)
        if selectedDNSID == server.id { selectedDNSID = savedDNS.first?.id }
    }

    // MARK: - 2. Per-domain DNS routing (inline quick-add + friendly DNS picker)

    private var perDomainCard: some View {
        Card(L10n.tr("Per-domain DNS"), symbol: "arrow.triangle.branch",
             trailing: AnyView(Button { editing = DomainResolver(domain: "", nameservers: []) } label: { Label(L10n.tr("Advanced…"), systemImage: "slider.horizontal.3") })) {
            Text(L10n.tr("Send lookups for a domain and its subdomains to a specific DNS server. Written to /etc/resolver by the background service so internal domains work even when a full-tunnel VPN is connected."))
                .font(.callout).foregroundStyle(.secondary)

            // Quick inline add row
            HStack(spacing: 8) {
                TextField(L10n.tr("Domain (e.g. app.example.com)"), text: $newDomain)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit(quickAddDomainResolver)

                Picker("DNS", selection: $selectedDNSID) {
                    if savedDNS.isEmpty {
                        Text(L10n.tr("Add a DNS above")).tag(UUID?.none)
                    } else {
                        ForEach(savedDNS) { server in
                            Text(server.displayLabel).tag(UUID?.some(server.id))
                        }
                    }
                }
                .labelsHidden()
                .frame(width: 210)

                Button(action: quickAddDomainResolver) {
                    Label(L10n.tr("Add"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty || savedDNS.isEmpty)
            }

            if let err = domainFormError {
                Label(err, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red)
            }

            if model.workspace.automation.resolvers.isEmpty {
                Text(L10n.tr("No per-domain DNS rules yet. Add a domain above and click Apply."))
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                Divider()
                ForEach(model.workspace.automation.resolvers) { r in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(get: { r.enabled }, set: { v in
                            if let i = model.workspace.automation.resolvers.firstIndex(where: { $0.id == r.id }) {
                                model.workspace.automation.resolvers[i].enabled = v
                            }
                        }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()

                        Text("*.\(r.domain)")
                            .font(.body.monospaced())
                            .foregroundStyle(r.enabled ? .primary : .secondary)

                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 6) {
                            ForEach(r.nameservers, id: \.self) { ns in
                                Pill(text: friendlyLabel(for: ns), color: .secondary)
                            }
                        }

                        Spacer()

                        if model.net.helperStatus?.resolvers?.active.contains(r.domain.lowercased()) == true {
                            Pill(text: L10n.tr("Active"), color: .green)
                        }
                        Button(L10n.tr("Edit…")) { editing = r }
                            .controlSize(.small)
                        Button(role: .destructive) {
                            model.workspace.automation.resolvers.removeAll { $0.id == r.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }

            ForEach(model.net.helperStatus?.resolvers?.errors ?? [], id: \.self) {
                Label($0, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout)
            }

            let foreign = model.net.resolverFiles.filter { !$0.managed }
            if !foreign.isEmpty {
                Divider()
                Text(L10n.tr("Other files in /etc/resolver (not managed by BlueIPRouter)")).font(.caption).foregroundStyle(.secondary)
                ForEach(foreign, id: \.domain) { f in
                    Text("*.\(f.domain) → \(f.nameservers.joined(separator: ", "))").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func quickAddDomainResolver() {
        let domain = newDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let dnsID = selectedDNSID, let server = savedDNS.first(where: { $0.id == dnsID }) else {
            domainFormError = L10n.tr("Select or add a saved DNS server first.")
            return
        }
        let candidate = DomainResolver(domain: domain, nameservers: [server.ip], enabled: true)
        if let err = candidate.validationError {
            domainFormError = err
            return
        }
        if let i = model.workspace.automation.resolvers.firstIndex(where: { $0.domain.lowercased() == domain }) {
            model.workspace.automation.resolvers[i].nameservers = [server.ip]
            model.workspace.automation.resolvers[i].enabled = true
        } else {
            model.workspace.automation.resolvers.append(candidate)
        }
        newDomain = ""
        domainFormError = nil
    }

    // MARK: - 3. Active macOS resolvers

    private var systemCard: some View {
        Card(L10n.tr("Resolvers macOS uses"), symbol: "list.bullet.rectangle") {
            if resolvers.isEmpty { Text(L10n.tr("Loading…")).foregroundStyle(.secondary) }
            ForEach(resolvers) { r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(r.domain.map { L10n.tr("For *.%@", $0) } ?? L10n.tr("Default (all other names)")).fontWeight(.medium)
                        if let i = r.interface { Pill(text: "\(model.displayName(i)) (\(i))", color: .secondary) }
                        Spacer()
                    }
                    ForEach(r.nameservers, id: \.self) { ns in
                        HStack {
                            Text(friendlyLabel(for: ns)).font(.callout.monospaced())
                            if let via = r.paths[ns] {
                                Text(L10n.tr("reached via %@ (%@)", model.displayName(via), via)).font(.caption).foregroundStyle(.secondary)
                                if let tunnel, via != tunnel, !(IPv4.isPrivate(ns) && r.domain != nil) {
                                    Pill(text: L10n.tr("Outside the VPN tunnel"), color: .orange, symbol: "exclamationmark.triangle")
                                }
                            }
                        }
                    }
                }
                Divider()
            }
            Text(L10n.tr("A resolver reached outside the tunnel sees which sites you look up. Fix it with a per-domain resolver above, DNS settings on the adapter, or the VPN's own DNS option."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Status

    /// Default resolvers that are reached outside the full-tunnel VPN.
    private var leakingServers: [String] {
        guard let tunnel else { return [] }
        return resolvers.filter { $0.domain == nil }.flatMap { r in
            r.nameservers.filter { ns in (r.paths[ns]).map { $0 != tunnel } ?? false }
        }
    }

    private var statusCard: some View {
        let leaking = leakingServers
        let defaults = resolvers.first { $0.domain == nil }?.nameservers ?? model.net.systemDNS
        let ok = leaking.isEmpty
        return Card {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 28)).foregroundStyle(ok ? Color.green : Color.orange)
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill((ok ? Color.green : Color.orange).opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusTitle(ok: ok)).font(.title3.weight(.semibold))
                    Text(defaults.isEmpty ? L10n.tr("No DNS servers found") : L10n.tr("DNS servers: %@", defaults.map(friendlyLabel).joined(separator: ", ")))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button(L10n.tr("Run Leak Check")) { model.selection = .leakCheck }.buttonStyle(.borderedProminent)
            }
            if !ok {
                Text(L10n.tr("%@ can see which sites you visit. Set a per-domain or VPN DNS under Advanced, or use the VPN's DNS option.", leaking.joined(separator: ", ")))
                    .font(.callout).foregroundStyle(.secondary)
            }
            let custom = model.workspace.automation.resolvers.count
            if custom > 0 {
                Text(L10n.tr("Per-domain DNS: %lld domains use their own servers.", custom)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func statusTitle(ok: Bool) -> String {
        if !ok { return L10n.tr("DNS goes outside the VPN") }
        return tunnel == nil ? L10n.tr("Using your network's DNS") : L10n.tr("DNS goes through the VPN")
    }
}

struct ResolverEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var resolver: DomainResolver
    @State private var servers = ""
    let savedDNS: [SavedDNSServer]

    init(resolver: DomainResolver, savedDNS: [SavedDNSServer] = []) {
        _resolver = State(initialValue: resolver)
        _servers = State(initialValue: resolver.nameservers.joined(separator: " "))
        self.savedDNS = savedDNS
    }

    private var draft: DomainResolver {
        var r = resolver
        r.domain = r.domain.trimmingCharacters(in: .whitespaces).lowercased()
        r.nameservers = servers.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).map(String.init)
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Per-domain Resolver")).font(.title2.weight(.semibold))
            Form {
                TextField(L10n.tr("Domain"), text: $resolver.domain, prompt: Text("app.example.com"))
                TextField(L10n.tr("Name servers"), text: $servers, prompt: Text("8.8.8.8 1.1.1.1"))
                Toggle(L10n.tr("Enabled"), isOn: $resolver.enabled)
            }
            if !savedDNS.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Click to insert a saved DNS:")).font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(savedDNS) { server in
                                Button(server.displayLabel) {
                                    let existing = servers.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).map(String.init)
                                    if !existing.contains(server.ip) {
                                        servers = (existing + [server.ip]).joined(separator: " ")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            Text(L10n.tr("Tip: if the name server is only reachable through a VPN, also add a routing rule that sends its IP through that VPN."))
                .font(.caption).foregroundStyle(.secondary)
            if let e = draft.validationError { Label(e, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    if let i = model.workspace.automation.resolvers.firstIndex(where: { $0.id == resolver.id }) {
                        model.workspace.automation.resolvers[i] = draft
                    } else {
                        model.workspace.automation.resolvers.append(draft)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(draft.validationError != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

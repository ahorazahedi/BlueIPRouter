import BlueIPRouterCore
import SwiftUI

struct KillSwitchView: View {
    @Environment(AppModel.self) private var model
    @State private var editingList: BlockList?
    @State private var allowText = ""
    @State private var showRules = false

    private var ks: KillSwitchConfig { model.workspace.killSwitch }
    private var live: KillSwitchStatus? { model.net.helperStatus?.killSwitch }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: L10n.tr("Kill Switch"), subtitle: L10n.tr("If your VPN drops, stop traffic from going out unprotected"))
                statusCard

                modeChooser
                if ks.mode == .destinations { blockListsCard } else { allowCard }
                advancedCard
            }
            .padding(24)
        }
        .sheet(item: $editingList) { list in BlockListEditor(list: list).environment(model) }
        .sheet(isPresented: $showRules) { rulesPreview }
        .onAppear { allowText = ks.allow.joined(separator: "\n") }
    }

    @State private var showAdvanced = false

    private var modeChooser: some View {
        HStack(alignment: .top, spacing: 16) {
            modeOption(.destinations, symbol: "nosign", title: L10n.tr("Block only selected services"),
                       detail: L10n.tr("Only the apps and sites you list are blocked when the VPN drops. Everything else keeps working."))
            modeOption(.fullSystem, symbol: "lock.fill", title: L10n.tr("Block everything if the VPN drops"),
                       detail: L10n.tr("Nothing leaves this Mac without the VPN, except your local network, the VPN server and your rules."))
        }
    }

    private func modeOption(_ m: KillSwitchConfig.Mode, symbol: String, title: String, detail: String) -> some View {
        let selected = ks.mode == m
        return Button { model.workspace.killSwitch.mode = m } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(selected ? Color.accentColor : .secondary).frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var advancedCard: some View {
        Card {
            DisclosureGroup(L10n.tr("Advanced"), isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("Guarded interfaces")).font(.headline)
                    Text(L10n.tr("Traffic leaving through these interfaces is filtered. Never guard the tunnel itself (utun)."))
                        .font(.callout).foregroundStyle(.secondary)
                    guardToggles
                    Divider()
                    Text(L10n.tr("Uses macOS's built-in pf firewall in its own anchor (%@); /etc/pf.conf is not modified.", BIR.pfAnchor))
                        .font(.callout).foregroundStyle(.secondary)
                    Button { showRules = true } label: { Label(L10n.tr("Preview pf Rules"), systemImage: "doc.plaintext") }
                }
                .padding(.top, 8)
            }
        }
    }

    @ViewBuilder
    private var guardToggles: some View {
        ForEach(guardCandidates) { i in
            Toggle(isOn: Binding(get: { ks.interfaces.contains(i.name) }, set: { on in
                var list = model.workspace.killSwitch.interfaces.filter { $0 != i.name }
                if on { list.append(i.name) }
                model.workspace.killSwitch.interfaces = list.sorted()
            })) {
                HStack {
                    Image(systemName: i.kind.symbol).frame(width: 20)
                    Text("\(model.displayName(i.name)) (\(i.name))")
                    if let ip = i.ipv4 { Text(ip).font(.caption.monospaced()).foregroundStyle(.secondary) }
                    if !i.isActive { Pill(text: L10n.tr("Inactive"), color: .secondary) }
                }
            }
        }
    }

    private var guardCandidates: [InterfaceInfo] {
        var list = model.net.interfaces.filter { ($0.kind.isPhysical || $0.kind == .ppp || $0.kind == .ipsec) && ($0.isActive || ks.interfaces.contains($0.name)) }
        for name in ks.interfaces where !list.contains(where: { $0.name == name }) {
            list.append(InterfaceInfo(snapshot: InterfaceSnapshot(name: name), hardwarePort: nil, serviceName: nil, router: nil, dns: [],
                                      kind: NetworkScanner.classify(name: name, port: nil), isFullTunnel: false, routeCount: 0))
        }
        return list
    }

    private var statusCard: some View {
        let tunnel = model.fullTunnel
        let active = live?.active == true && live?.pfEnabled == true
        return Card {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: active ? "hand.raised.fill" : "hand.raised.slash")
                    .font(.system(size: 34)).foregroundStyle(active ? .green : .secondary)
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14).fill((active ? Color.green : .secondary).opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(active ? L10n.tr("Armed") : (ks.enabled ? L10n.tr("On, not applied yet") : L10n.tr("Off"))).font(.title.weight(.semibold))
                    if active {
                        Text(tunnel != nil
                             ? L10n.tr("Tunnel %@ is up, so protected traffic flows through it. If it drops, %@ block it.", tunnel!.name, live!.interfaces.joined(separator: ", "))
                             : L10n.tr("No tunnel is up: protected traffic is being blocked on %@ right now.", live!.interfaces.joined(separator: ", ")))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.tr("Turn it on, choose what to block, then apply."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(live?.errors ?? [], id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.red) }
                }
                Spacer()
                Toggle("", isOn: Binding(get: { ks.enabled }, set: { on in
                    model.workspace.killSwitch.enabled = on
                    if on && model.workspace.killSwitch.interfaces.isEmpty {
                        model.workspace.killSwitch.interfaces = model.defaultGuardedInterfaces
                    }
                }))
                    .toggleStyle(.switch).controlSize(.large).labelsHidden()
                    .help(L10n.tr("Turn on, then press Apply"))
            }
            if active {
                Divider()
                HStack(spacing: 20) {
                    KeyValueRow(key: L10n.tr("Mode"), value: live!.mode == .destinations ? L10n.tr("Selected services") : L10n.tr("Everything except allowed"), mono: false)
                    KeyValueRow(key: live!.mode == .destinations ? L10n.tr("Blocked ranges") : L10n.tr("Allowed ranges"),
                                value: "\(live!.mode == .destinations ? live!.blocked.count : live!.allowed.count)", mono: false)
                }
                HStack {
                    Spacer()
                    Button(L10n.tr("Turn Off Now"), role: .destructive) { Task { await model.turnOffKillSwitchNow() } }
                }
            }
        }
    }

    private var blockListsCard: some View {
        Card(L10n.tr("Blocked services"), symbol: "nosign",
             trailing: AnyView(Button { editingList = BlockList(name: "", entries: []) } label: { Label(L10n.tr("Add List"), systemImage: "plus") })) {
            if ks.blockLists.isEmpty { Text(L10n.tr("No lists. Add one with the IP ranges or domains of a service.")).foregroundStyle(.secondary) }
            ForEach(ks.blockLists) { list in
                HStack(alignment: .top) {
                    Toggle("", isOn: Binding(get: { list.enabled }, set: { v in
                        if let i = model.workspace.killSwitch.blockLists.firstIndex(where: { $0.id == list.id }) { model.workspace.killSwitch.blockLists[i].enabled = v }
                    })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(list.name).fontWeight(.medium)
                        Text(L10n.tr("%lld entries · ", list.entries.count) + list.entries.prefix(5).joined(separator: ", ") + (list.entries.count > 5 ? " …" : ""))
                            .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if list.sourceURL != nil {
                        Button(L10n.tr("Update from Source")) { Task { await model.updateBlockList(list.id) } }
                            .help(list.sourceURL ?? "")
                    }
                    Button(L10n.tr("Edit…")) { editingList = list }
                    if list.id != BlockList.telegramID {
                        Button(role: .destructive) { model.workspace.killSwitch.blockLists.removeAll { $0.id == list.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                if list.id != ks.blockLists.last?.id { Divider() }
            }
            if !ks.blockLists.contains(where: { $0.id == BlockList.telegramID }) {
                Button(L10n.tr("Add Telegram Preset")) { model.workspace.killSwitch.blockLists.insert(BlockList.telegram, at: 0) }
            }
            conflictWarning
        }
    }

    @ViewBuilder
    private var conflictWarning: some View {
        let ruleIPs = model.net.helperStatus?.installedRoutes.filter { r in ks.interfaces.contains(r.interface ?? "") }.map(\.destination) ?? []
        let blockedByRule = ruleIPs.filter { ip in ks.blockLists.filter(\.enabled).flatMap(\.entries).contains { CIDR.normalize($0).map { CIDR.contains($0, ip: ip) } ?? false } }
        if !blockedByRule.isEmpty {
            Label(L10n.tr("Your routing rules send %@ through a guarded interface, but a block list covers it, so it will be blocked.", blockedByRule.joined(separator: ", ")),
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
        }
    }

    private var allowCard: some View {
        Card(L10n.tr("Allowed through guarded interfaces"), symbol: "checkmark.shield") {
            allowToggles
            Divider()
            learnedServersRow
            Divider()
            extraAllowEditor
        }
    }

    private var localNetworksLabel: String {
        let nets = NetworkFacts.attachedNetworks(model.net.interfaces.map(\.snapshot), names: ks.interfaces)
        return L10n.tr("Local networks (%@), link-local, multicast", nets.joined(separator: ", "))
    }

    private var dnsLabel: String {
        L10n.tr("DNS to the system resolvers (%@)", model.net.systemDNS.joined(separator: ", "))
    }

    @ViewBuilder
    private var allowToggles: some View {
        @Bindable var model = model
        Toggle(localNetworksLabel, isOn: $model.workspace.killSwitch.allowLocalNetworks)
        Toggle(L10n.tr("Destinations of your routing rules"), isOn: $model.workspace.killSwitch.allowRuleDestinations)
        Toggle(dnsLabel, isOn: $model.workspace.killSwitch.allowDNS)
        Toggle(L10n.tr("DHCP (keeps Wi-Fi getting an address)"), isOn: $model.workspace.killSwitch.allowDHCP)
        Toggle(L10n.tr("Learn VPN servers automatically (xray, sing-box, v2ray, OpenVPN…)"), isOn: $model.workspace.killSwitch.learnVPNServers)
    }

    private var learnedServersRow: some View {
        let learned = model.net.learnedServers
        let noTunnel = model.fullTunnel == nil
        let text: String = learned.isEmpty ? L10n.tr("None yet. Connect your VPN, then press Detect.") : learned.joined(separator: ", ")
        let color: Color = learned.isEmpty ? .orange : .secondary
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("VPN servers learned")).fontWeight(.medium)
                Text(text).font(.callout.monospaced()).foregroundStyle(color)
            }
            Spacer()
            Button(L10n.tr("Detect VPN Servers")) { Task { await model.detectVPNServers() } }
                .disabled(noTunnel)
                .help(noTunnel ? L10n.tr("Connect your full-tunnel VPN first") : L10n.tr("Finds the servers your VPN core is connected to right now"))
            Button(L10n.tr("Forget")) { Task { await model.forgetLearnedServers() } }.disabled(learned.isEmpty)
        }
    }

    @ViewBuilder
    private var extraAllowEditor: some View {
        Text(L10n.tr("Extra allowed destinations (one per line: IP, CIDR or domain)")).fontWeight(.medium)
        TextEditor(text: $allowText)
            .font(.body.monospaced()).frame(minHeight: 80)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
            .onChange(of: allowText) { _, v in
                let items: [String] = v.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " }).map(String.init)
                model.workspace.killSwitch.allow = items
            }
        if model.net.learnedServers.isEmpty && ks.allow.isEmpty {
            Label(L10n.tr("Without the VPN server allowed, the VPN cannot reconnect while this mode is on."), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        }
    }

    private func previewText() -> String {
        let cfg = ks
        let blocked: [String] = cfg.blockLists.filter(\.enabled).flatMap(\.entries).compactMap(CIDR.normalize)
        var allowed: [String] = cfg.allow.compactMap(CIDR.normalize)
        allowed += model.net.learnedServers.compactMap(CIDR.normalize)
        if cfg.allowLocalNetworks {
            allowed += NetworkFacts.attachedNetworks(model.net.interfaces.map(\.snapshot), names: cfg.interfaces)
            allowed += KillSwitchCompiler.linkLocalRanges
        }
        if cfg.allowRuleDestinations {
            allowed += model.net.helperStatus?.installedRoutes.map(\.key) ?? []
        }
        let dns: [String] = cfg.allowDNS ? model.net.systemDNS : []
        return KillSwitchCompiler.compile(mode: cfg.mode, interfaces: cfg.interfaces, blocked: blocked, allowed: allowed,
                                          dnsServers: dns, allowDHCP: cfg.allowDHCP)
    }

    private var rulesPreview: some View {
        let text = previewText()
        return VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("pf rules for anchor %@", BIR.pfAnchor)).font(.title3.weight(.semibold))
            Text(L10n.tr("Domains are resolved by the helper when applied, so they are not shown here.")).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 320)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            HStack { Spacer(); Button(L10n.tr("Done")) { showRules = false }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 720)
    }
}

struct BlockListEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var list: BlockList
    @State private var text = ""

    init(list: BlockList) {
        _list = State(initialValue: list)
        _text = State(initialValue: list.entries.joined(separator: "\n"))
    }

    private var entries: [String] { text.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " }).map(String.init) }
    private var invalid: [String] { entries.filter { KSEntry.parse($0) == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.workspace.killSwitch.blockLists.contains { $0.id == list.id } ? L10n.tr("Edit Block List") : L10n.tr("New Block List")).font(.title2.weight(.semibold))
            TextField(L10n.tr("Name"), text: $list.name, prompt: Text(L10n.tr("e.g. WhatsApp")))
            Text(L10n.tr("IP ranges (IPv4 or IPv6 CIDR) or domains, one per line")).font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.body.monospaced()).frame(height: 240)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.1)))
            TextField(L10n.tr("Source URL for updates (optional, plain list of CIDRs)"), text: Binding(get: { list.sourceURL ?? "" }, set: { list.sourceURL = $0.isEmpty ? nil : $0 }))
            if !invalid.isEmpty { Label(L10n.tr("Invalid: %@", invalid.joined(separator: ", ")), systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Save")) {
                    list.entries = entries
                    if let i = model.workspace.killSwitch.blockLists.firstIndex(where: { $0.id == list.id }) {
                        model.workspace.killSwitch.blockLists[i] = list
                    } else {
                        model.workspace.killSwitch.blockLists.append(list)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(list.name.trimmingCharacters(in: .whitespaces).isEmpty || entries.isEmpty || !invalid.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

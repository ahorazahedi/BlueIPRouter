import BlueIPRouterCore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    @State private var quickQuery = ""
    @State private var showIdentity = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: L10n.tr("Home"), subtitle: L10n.tr("Is your traffic going where you want it?"))
                statusCard
                quickCheck
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
                    localTile
                    Button { showIdentity = true } label: { publicTile }
                        .buttonStyle(.plain)
                        .help(L10n.tr("Show IPv6, location and time zone"))
                        .popover(isPresented: $showIdentity, arrowEdge: .bottom) {
                            PublicIdentityCard().frame(width: 560).padding(8)
                        }
                    egressTile
                }
                publicByPath
            }
            .padding(24)
        }
    }

    // MARK: - Status

    private var statusCard: some View {
        let items = model.attentionItems
        return Card {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: items.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(items.isEmpty ? Color.green : Color.orange)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 12).fill((items.isEmpty ? Color.green : Color.orange).opacity(0.12)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(items.isEmpty ? L10n.tr("All good") : (items.count == 1 ? L10n.tr("1 thing needs attention") : L10n.tr("%lld things need attention", items.count)))
                        .font(.title2.weight(.semibold))
                    Text(summaryLine).foregroundStyle(.secondary)
                }
                Spacer()
            }
            statusChips
            ForEach(items) { item in
                Divider()
                attentionRow(item)
            }
        }
    }

    private var summaryLine: String {
        let active = (model.net.helperStatus?.rules ?? []).filter { $0.state == .applied }.count
        let via = model.net.internetRoute?.interface.map { model.displayName($0) } ?? L10n.tr("no connection")
        return L10n.tr("%@ active · Internet goes through %@", L10n.pluralRule(active), via)
    }

    private var statusChips: some View {
        let serviceOn = model.backgroundServiceRunning
        let ks = model.net.helperStatus?.killSwitch?.active == true
        return HStack(spacing: 8) {
            Button { model.selection = .service } label: {
                Pill(text: serviceOn ? L10n.tr("Background service on") : L10n.tr("Background service off"),
                     color: serviceOn ? .green : .secondary, symbol: "clock.arrow.circlepath")
            }
            .buttonStyle(.plain)
            .help(L10n.tr("Keeps your rules in place after restarts and network changes"))
            Button { model.selection = .killSwitch } label: {
                Pill(text: ks ? L10n.tr("Kill switch armed") : L10n.tr("Kill switch off"), color: ks ? .green : .secondary, symbol: "hand.raised")
            }
            .buttonStyle(.plain)
            vpnChip
        }
    }

    @ViewBuilder
    private var vpnChip: some View {
        if let tunnel = model.vpnEgress {
            Pill(text: L10n.tr("VPN connected (%@)", model.displayName(tunnel.name)), color: .blue, symbol: "lock.shield")
        } else {
            Pill(text: L10n.tr("No VPN"), color: .secondary, symbol: "lock.open")
        }
    }

    private func attentionRow(_ item: AttentionItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).fontWeight(.medium)
                Text(item.message).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button(item.actionTitle) { model.perform(item.action) }
        }
    }

    // MARK: - Quick path check

    private var quickCheck: some View {
        Card(L10n.tr("Where does it go?"), symbol: "magnifyingglass") {
            HStack {
                TextField(L10n.tr("Type a website or IP, e.g. example.com"), text: $quickQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(runQuickCheck)
                Button(L10n.tr("Check"), action: runQuickCheck)
                    .buttonStyle(.borderedProminent)
                    .disabled(quickQuery.trimmingCharacters(in: .whitespaces).isEmpty || model.pathChecking)
                if model.pathChecking { ProgressView().controlSize(.small) }
            }
            if let r = model.pathResult, !quickQuery.isEmpty, PathAnalyzer.normalize(quickQuery) == r.query {
                quickResult(r)
            }
        }
    }

    private func runQuickCheck() {
        let q = quickQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        Task { await model.checkPath(q) }
    }

    @ViewBuilder
    private func quickResult(_ r: PathCheckResult) -> some View {
        if let e = r.error, r.hops.isEmpty {
            Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        ForEach(r.hops.prefix(3)) { hop in
            hopRow(hop)
        }
        HStack {
            if r.hops.count > 3 {
                Text(L10n.tr("and %lld more addresses", r.hops.count - 3)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.tr("Details")) { model.selection = .pathCheck }.buttonStyle(.link)
            Button(L10n.tr("Make a Rule…")) { model.selection = .rules; model.newRule(destination: r.query) }.buttonStyle(.link)
        }
    }

    private func hopRow(_ hop: PathHop) -> some View {
        HStack(spacing: 10) {
            Image(systemName: hop.verdict.symbol).foregroundStyle(hop.verdict.color).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(hop.headline).fontWeight(.medium)
                Text("\(hop.ip) · \(hop.interfaceLabel)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var primary: InterfaceInfo? { model.localInterface }

    private var localTile: some View {
        StatTile(title: L10n.tr("Local IP"), value: primary?.ipv4 ?? "—",
                 detail: primary.map { L10n.tr("%@ (%@) · router %@", model.displayName($0.name), $0.name, $0.router ?? "—") } ?? L10n.tr("No Wi-Fi or Ethernet connection"),
                 symbol: "laptopcomputer", tint: .blue)
    }

    private var publicTile: some View {
        let d = model.publicIPs.first { $0.id == "default" }
        return StatTile(title: L10n.tr("Public IPv4"), value: d?.v4?.ip ?? (model.publicIPLoading ? L10n.tr("Checking…") : "—"),
                        detail: d?.v4.map { [$0.location, $0.org].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
                            ?? d?.v4Error ?? L10n.tr("Default path"),
                        symbol: "globe", tint: .teal,
                        badge: d?.v4?.flag, badgeHelp: d?.v4?.country)
    }

    private var egressTile: some View {
        let route = model.net.internetRoute
        let iface = model.interface(route?.interface)
        let tint: Color = iface?.kind == .tunnel ? .purple : (iface?.kind.isVPN == true ? .blue : .green)
        return StatTile(title: L10n.tr("Internet goes through"),
                        value: route?.interface.map { model.displayName($0) } ?? L10n.tr("No route"),
                        detail: route.map { L10n.tr("%@ via %@ · route %@", $0.interface ?? "?", $0.gateway ?? "—", $0.matchedRouteLabel) } ?? "",
                        symbol: iface?.kind.symbol ?? "arrow.up.right", tint: tint)
    }

    private var publicByPath: some View {
        Card(L10n.tr("Public IP by path"), symbol: "globe.europe.africa",
             trailing: AnyView(HStack {
                 if let t = model.publicIPUpdated { Text(t.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                 Button { Task { await model.refreshPublicIPs() } } label: {
                     if model.publicIPLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                 }.buttonStyle(.borderless).help(L10n.tr("Check the public address each path exits with"))
             })) {
            if model.publicIPs.isEmpty {
                Text(model.publicIPLoading ? L10n.tr("Checking…") : L10n.tr("Not checked yet")).foregroundStyle(.secondary)
            }
            ForEach(model.publicIPs) { r in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).fontWeight(.medium)
                        if let e = r.error {
                            Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        } else if let id = r.primary {
                            Text([id.location, id.org].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    if let ms = r.latencyMs { Text(L10n.tr("%.0f ms", ms)).font(.caption).foregroundStyle(.secondary) }
                    if let flag = r.primary?.flag { Text(flag).help(r.primary?.country ?? "") }
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(r.v4?.ip ?? (r.error == nil ? L10n.tr("no IPv4") : "—")).font(.body.monospaced()).textSelection(.enabled)
                        if let v6 = r.v6?.ip { Text(v6).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                if r.id != model.publicIPs.last?.id { Divider() }
            }
        }
    }
}

/// The default path's public identity, laid out like the `myip` shell function: IPv4 and IPv6 with
/// location, ISP/org, time zone and coordinates.
struct PublicIdentityCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let d = model.publicIPs.first { $0.id == "default" }
        Card(L10n.tr("My public IP"), symbol: "person.badge.shield.checkmark",
             trailing: AnyView(HStack(spacing: 8) {
                 if let t = model.publicIPUpdated { Text(L10n.tr("Checked %@", t.formatted(date: .omitted, time: .shortened))).font(.caption).foregroundStyle(.secondary) }
                 Button { Task { await model.refreshPublicIPs() } } label: {
                     if model.publicIPLoading { ProgressView().controlSize(.small) } else { Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise") }
                 }
                 .disabled(model.publicIPLoading)
             })) {
            HStack(alignment: .top, spacing: 16) {
                column("IPv4", d?.v4, error: d?.v4Error)
                Divider()
                column("IPv6", d?.v6, error: d?.v6Error)
            }
            if let egress = model.net.internetRoute?.interface {
                Text(L10n.tr("As seen through the system default path: %@ (%@).", model.displayName(egress), egress))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func column(_ label: String, _ id: IPIdentity?, error: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                if let id {
                    if let flag = id.flag { Text(flag).font(.title2).help(id.country ?? "") }
                    Text(id.ip).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.6)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id.ip, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help(L10n.tr("Copy"))
                } else {
                    Text(model.publicIPLoading ? L10n.tr("Checking…") : L10n.tr("not available")).font(.title3).foregroundStyle(.secondary)
                }
            }
            if let id {
                KeyValueRow(key: L10n.tr("Location"), value: id.location, mono: false)
                KeyValueRow(key: L10n.tr("ISP/Org"), value: id.org ?? "", mono: false)
                KeyValueRow(key: L10n.tr("Timezone"), value: id.timezone ?? "", mono: false)
                KeyValueRow(key: L10n.tr("Coords"), value: id.coords ?? "")
            } else if let error, !model.publicIPLoading {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

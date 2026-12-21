import BlueIPRouterCore
import SwiftUI

struct RulesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<UUID>()
    @State private var search = ""
    @State private var confirmDelete = false

    private var rules: [RouteRule] {
        let q = search.lowercased()
        guard !q.isEmpty else { return model.workspace.rules }
        return model.workspace.rules.filter {
            $0.name.lowercased().contains(q) || $0.destinations.contains { $0.contains(q) } || $0.notes.lowercased().contains(q)
        }
    }

    private var pendingIDs: Set<UUID> { Set(model.pendingChanges.map(\.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: L10n.tr("Rules"), subtitle: L10n.tr("Choose which websites and IPs use Wi-Fi, the VPN or another connection")) {
                HStack {
                    Button { model.showImport = true } label: { Label(L10n.tr("Import Static Routes"), systemImage: "square.and.arrow.down") }
                        .help(L10n.tr("Turn routes added by hand or by scripts into managed rules"))
                    Button { model.newRule() } label: { Label(L10n.tr("New Rule"), systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                }
            }

            if model.workspace.rules.isEmpty {
                ContentUnavailableView {
                    Label(L10n.tr("No rules yet"), systemImage: "arrow.triangle.branch")
                } description: {
                    Text(L10n.tr("A rule sends a website or IP over Wi-Fi, through the VPN, or through another connection."))
                } actions: {
                    Button(L10n.tr("Add Your First Rule")) { model.newRule() }.buttonStyle(.borderedProminent)
                    Button(L10n.tr("Import Existing Static Routes…")) { model.showImport = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                table
            }
        }
        .padding(24)
        .searchable(text: $search, placement: .toolbar, prompt: L10n.tr("Search rules"))
        .confirmationDialog(L10n.tr("Delete %@?", L10n.pluralRule(selection.count)), isPresented: $confirmDelete) {
            Button(L10n.tr("Delete"), role: .destructive) { model.deleteRules(selection); selection = [] }
        } message: {
            Text(L10n.tr("Their routes are removed when you apply changes."))
        }
    }

    private var table: some View {
        Table(rules, selection: $selection) {
            TableColumn(L10n.tr("On")) { rule in
                Toggle("", isOn: Binding(get: { rule.enabled }, set: { model.setEnabled(rule.id, $0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            .width(44)
            TableColumn(L10n.tr("Name")) { rule in
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name).fontWeight(.medium)
                    if !rule.notes.isEmpty { Text(rule.notes).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .width(min: 120, ideal: 180)
            TableColumn(L10n.tr("Destinations")) { rule in
                Text(rule.destinations.joined(separator: ", ")).font(.callout.monospaced()).lineLimit(2)
                    .help(rule.destinations.joined(separator: "\n"))
            }
            .width(min: 140, ideal: 220)
            TableColumn(L10n.tr("Goes through")) { rule in
                Text(model.describe(rule.via)).lineLimit(1)
            }
            .width(min: 140, ideal: 210)
            TableColumn(L10n.tr("After restart")) { rule in
                Toggle(isOn: Binding(get: { rule.persistent }, set: { model.setPersistent(rule.id, $0) })) {
                    Text(rule.persistent ? L10n.tr("Kept") : L10n.tr("Not kept"))
                }
                .toggleStyle(.checkbox)
                .help(rule.persistent ? L10n.tr("Restored at boot by the background service") : L10n.tr("Removed at the next reboot"))
            }
            .width(min: 90, ideal: 100)
            TableColumn(L10n.tr("Status")) { rule in
                let st = model.status(for: rule)
                let live = model.net.liveRoutes[rule.id]
                ruleStateView(st, rule: rule, pending: pendingIDs.contains(rule.id), live: live)
                    .help(pendingIDs.contains(rule.id) && live?.allLive == true
                          ? L10n.tr("All %lld routes of this rule already exist on this Mac, but BlueIPRouter does not manage them yet. Apply to take them over and keep them after reboot.", live!.expected)
                          : (st?.messages ?? []).joined(separator: "\n"))
            }
            .width(min: 90, ideal: 110)
            TableColumn(L10n.tr("Addresses")) { rule in
                let st = model.status(for: rule)
                Text(resolvedSummary(st)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    .help(((st?.routes ?? []) + (st?.messages ?? [])).joined(separator: "\n"))
            }
            .width(min: 100, ideal: 180)
        }
        .cardTable()
        .contextMenu(forSelectionType: UUID.self) { ids in
            if ids.count == 1, let id = ids.first, let rule = model.workspace.rules.first(where: { $0.id == id }) {
                Button(L10n.tr("Edit…")) { model.editingRule = rule }
                Button(L10n.tr("Duplicate")) { model.duplicate(rule) }
                Button(rule.enabled ? L10n.tr("Disable") : L10n.tr("Enable")) { model.setEnabled(id, !rule.enabled) }
                if let first = rule.destinations.first {
                    Button(L10n.tr("Check Path for %@", first)) { model.openPathCheck(first) }
                }
                Divider()
            }
            Button(L10n.tr("Delete"), role: .destructive) { selection = ids; confirmDelete = true }
        } primaryAction: { ids in
            if let id = ids.first, let rule = model.workspace.rules.first(where: { $0.id == id }) { model.editingRule = rule }
        }
        .onDeleteCommand { if !selection.isEmpty { confirmDelete = true } }
    }

    private func resolvedSummary(_ st: RuleStatus?) -> String {
        guard let st else { return "—" }
        if !st.resolved.isEmpty {
            return st.resolved.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.joined(separator: ", "))" }.joined(separator: "\n")
        }
        if let m = st.messages.first { return m }
        return st.routes.joined(separator: "\n")
    }
}

// MARK: - Editor

struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var rule: RouteRule
    @State private var destinationsText = ""
    @State private var mode = 0
    @State private var interfaceName = ""
    @State private var gateway = ""
    @State private var preview: [String: [String]] = [:]
    @State private var resolving = false

    init(rule: RouteRule) {
        _rule = State(initialValue: rule)
        _destinationsText = State(initialValue: rule.destinations.joined(separator: "\n"))
        switch rule.via {
        case .interfaceRouter(let i): _mode = State(initialValue: 0); _interfaceName = State(initialValue: i)
        case .interfaceDirect(let i): _mode = State(initialValue: 1); _interfaceName = State(initialValue: i)
        case .gateway(let g): _mode = State(initialValue: 2); _gateway = State(initialValue: g)
        }
    }

    private var isNew: Bool { !model.workspace.rules.contains { $0.id == rule.id } }

    private var draft: RouteRule {
        var r = rule
        if r.name.trimmingCharacters(in: .whitespaces).isEmpty { r.name = autoName }
        r.destinations = destinationsText.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        switch mode {
        case 0: r.via = .interfaceRouter(interfaceName)
        case 1: r.via = .interfaceDirect(interfaceName)
        default: r.via = .gateway(gateway.trimmingCharacters(in: .whitespaces))
        }
        return r
    }

    private var interfaceChoices: [InterfaceInfo] {
        var list = model.net.interfaces.filter { !$0.isSystemNoise || $0.name == interfaceName }
        if !list.contains(where: { $0.name == interfaceName }) {
            list.append(InterfaceInfo(snapshot: InterfaceSnapshot(name: interfaceName),
                                      hardwarePort: nil, serviceName: nil, router: nil, dns: [], kind: .other, isFullTunnel: false, routeCount: 0))
        }
        return list
    }

    private enum Template { case offVPN, viaVPN, custom }
    @State private var template: Template?
    @State private var showAdvanced = false

    /// The VPN interface a "through the VPN" rule should use, if one is connected.
    private var vpnInterface: InterfaceInfo? {
        model.fullTunnel ?? model.net.interfaces.first { $0.kind.isVPN && $0.isActive }
    }

    /// Existing settings that only the Advanced section shows. Open it so an edit never hides them.
    private var hasAdvancedSettings: Bool {
        mode != 0 || !rule.notes.isEmpty || rule.keepRoutesOnRemove == true || !rule.persistent || !rule.enabled
    }

    private var autoName: String {
        let first = destinationsText.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == " " }).first.map(String.init) ?? ""
        let target = mode == 2 ? gateway : model.displayName(interfaceName)
        guard !first.isEmpty else { return "" }
        return L10n.tr("%@ via %@", first, target)
    }

    var body: some View {
        VStack(spacing: 0) {
            editorHeader
            Divider()
            Form {
                if isNew { templateSection }
                destinationsSection
                routeSection
                nameSection
                advancedSection
                if !draft.validationErrors.isEmpty {
                    Section {
                        ForEach(draft.validationErrors, id: \.self) { Label($0, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            editorFooter
        }
        .frame(width: 640, height: 760)
        .onAppear { if hasAdvancedSettings { showAdvanced = true } }
    }

    private var editorHeader: some View {
        HStack {
            Image(systemName: "arrow.triangle.branch").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(isNew ? L10n.tr("New Rule") : L10n.tr("Edit Rule")).font(.title2.weight(.semibold))
                Text(L10n.tr("Choose what the rule covers and where its traffic should go.")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
    }

    private var templateSection: some View {
        Section(L10n.tr("Start from")) {
            HStack(spacing: 10) {
                templateButton(.offVPN, symbol: "wifi", title: L10n.tr("Keep off the VPN"),
                               detail: L10n.tr("Go straight over Wi-Fi or Ethernet"))
                templateButton(.viaVPN, symbol: "lock.shield", title: L10n.tr("Send through the VPN"),
                               detail: vpnInterface == nil ? L10n.tr("Connect your VPN first") : L10n.tr("Always use %@", model.displayName(vpnInterface!.name)))
                    .disabled(vpnInterface == nil)
                templateButton(.custom, symbol: "slider.horizontal.3", title: L10n.tr("Custom"),
                               detail: L10n.tr("Pick any connection"))
            }
        }
    }

    private func templateButton(_ t: Template, symbol: String, title: String, detail: String) -> some View {
        let selected = template == t
        return Button { choose(t) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
                Text(title).fontWeight(.semibold)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private func choose(_ t: Template) {
        template = t
        switch t {
        case .offVPN:
            mode = 0
            if let lan = model.localInterface?.name { interfaceName = lan }
        case .viaVPN:
            mode = 0
            if let vpn = vpnInterface?.name { interfaceName = vpn }
        case .custom:
            break
        }
    }

    private var destinationsSection: some View {
        Section {
            TextEditor(text: $destinationsText)
                .font(.body.monospaced())
                .frame(minHeight: 80)
            destinationChips
        } header: {
            Text(L10n.tr("1. What should this rule cover?"))
        } footer: {
            Text(L10n.tr("Websites (example.com), IP addresses (203.0.113.10) or networks (10.20.0.0/16), one per line. Website addresses are looked up again automatically when they change."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var routeSection: some View {
        Section(L10n.tr("2. Where should it go?")) {
            if mode == 2 {
                Text(L10n.tr("Through gateway %@ (change it under Advanced).", gateway.isEmpty ? "—" : gateway))
                    .foregroundStyle(.secondary)
            } else {
                Picker(L10n.tr("Send through"), selection: $interfaceName) {
                    ForEach(interfaceChoices) { i in
                        Text(choiceLabel(i)).tag(i.name)
                    }
                }
                Text(modeHelp).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func choiceLabel(_ i: InterfaceInfo) -> String {
        var s = "\(model.displayName(i.name)) (\(i.name))"
        if let ip = i.ipv4 { s += " · \(ip)" }
        if !i.isActive { s += L10n.tr(" (inactive)") }
        return s
    }

    private var nameSection: some View {
        Section(L10n.tr("3. Name (optional)")) {
            TextField(L10n.tr("Name"), text: $rule.name, prompt: Text(autoName.isEmpty ? L10n.tr("e.g. Office servers direct") : autoName))
        }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup(L10n.tr("Advanced"), isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(L10n.tr("Rule is on"), isOn: $rule.enabled)
                    Toggle(L10n.tr("Keep after restart"), isOn: $rule.persistent)
                    Toggle(L10n.tr("Leave routes in place when this rule is removed"),
                           isOn: Binding(get: { rule.keepRoutesOnRemove ?? false }, set: { rule.keepRoutesOnRemove = $0 ? true : nil }))
                        .help(L10n.tr("Use for routes another app also needs, like a VPN server's own route."))
                    TextField(L10n.tr("Notes"), text: $rule.notes, prompt: Text(L10n.tr("Optional")))
                    Picker(L10n.tr("How to send"), selection: $mode) {
                        Text(L10n.tr("Through the connection's router (recommended)")).tag(0)
                        Text(L10n.tr("Straight out of the connection (VPN, PPP)")).tag(1)
                        Text(L10n.tr("Through a gateway IP you enter")).tag(2)
                    }
                    if mode == 2 {
                        TextField(L10n.tr("Gateway IP"), text: $gateway, prompt: Text("192.168.1.1"))
                            .font(.body.monospaced())
                    }
                    previewBlock
                }
                .padding(.top, 8)
            }
        }
    }

    private var previewBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("What will run")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(previewCommands, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
            Button { Task { await resolvePreview() } } label: {
                if resolving { ProgressView().controlSize(.small) } else { Label(L10n.tr("Resolve domains now"), systemImage: "magnifyingglass") }
            }
            .disabled(!draft.parsedDestinations.contains { if case .domain = $0 { return true }; return false })
        }
    }

    private var editorFooter: some View {
        HStack {
            if !isNew {
                Button(L10n.tr("Delete"), role: .destructive) { model.deleteRules([rule.id]); dismiss() }
            }
            Spacer()
            Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(L10n.tr("Save")) { model.upsert(draft); dismiss() }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.validationErrors.isEmpty)
            Button(L10n.tr("Save & Apply")) {
                model.upsert(draft)
                dismiss()
                Task { await model.apply() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!draft.validationErrors.isEmpty)
        }
        .padding(16)
    }

    private var modeHelp: String {
        let info = model.interface(interfaceName)
        if mode == 0 {
            if let r = info?.router { return L10n.tr("Uses %@'s current router (%@). If the router changes (e.g. another Wi-Fi network), routes follow it automatically.", interfaceName, r) }
            if info?.snapshot.isPointToPoint == true { return L10n.tr("%@ is point-to-point, so traffic is sent directly on it.", interfaceName) }
            return L10n.tr("%@ has no router right now; the rule waits until it gets one.", interfaceName)
        }
        return L10n.tr("Sends packets straight out of %@ without a gateway. Use this for VPN/PPP/tunnel interfaces.", interfaceName)
    }

    private var destinationChips: some View {
        let parts = draft.destinations
        return FlowLayout(spacing: 6) {
            ForEach(parts, id: \.self) { p in
                if let d = Destination.parse(p) {
                    Pill(text: "\(d.kindLabel): \(d.display)", color: .accentColor)
                } else {
                    Pill(text: L10n.tr("Invalid: %@", p), color: .red, symbol: "exclamationmark.triangle")
                }
            }
        }
    }

    private var previewCommands: [String] {
        let r = draft
        var hop: String
        switch r.via {
        case .interfaceRouter(let i):
            if let router = model.interface(i)?.router { hop = router } else { hop = "-interface \(i)" }
        case .interfaceDirect(let i): hop = "-interface \(i)"
        case .gateway(let g): hop = g.isEmpty ? L10n.tr("<gateway>") : g
        }
        var lines: [String] = []
        for d in r.parsedDestinations {
            switch d {
            case .host(let ip): lines.append("route -n add -host \(ip) \(hop)")
            case .network(let a, let p): lines.append("route -n add -net \(a)/\(p) \(hop)")
            case .domain(let name):
                if let ips = preview[name] {
                    lines += ips.map { "route -n add -host \($0) \(hop)    # \(name)" }
                } else {
                    lines.append(L10n.tr("route -n add -host <each IPv4 of %@> %@", name, hop))
                }
            }
        }
        return lines.isEmpty ? [L10n.tr("Add a destination to see the commands.")] : lines
    }

    private func resolvePreview() async {
        resolving = true
        defer { resolving = false }
        let names: [String] = draft.parsedDestinations.compactMap { if case .domain(let n) = $0 { return n }; return nil }
        let result = await Task.detached { () -> [String: [String]] in
            var out: [String: [String]] = [:]
            for n in names { out[n] = Resolver.resolve(n) ?? [L10n.tr("(no IPv4 address)")] }
            return out
        }.value
        preview = result
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 500
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

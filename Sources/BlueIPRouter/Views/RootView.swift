import BlueIPRouterCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: groupBinding) {
                ForEach(SidebarGroup.allCases) { g in
                    groupRow(g)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            VStack(spacing: 0) {
                GroupTabBar()
                Group {
                    switch model.selection ?? .dashboard {
                    case .dashboard: DashboardView()
                    case .connections: ConnectionsView()
                    case .traffic: TrafficView()
                    case .speedTest: SpeedTestView()
                    case .profiles: ProfilesView()
                    case .blockList: BlockListView()
                    case .dns: DNSView()
                    case .leakCheck: LeakCheckView()
                    case .automation: AutomationView()
                    case .rules: RulesView()
                    case .killSwitch: KillSwitchView()
                    case .routes: RoutingTableView()
                    case .pathCheck: PathCheckView()
                    case .adapters: AdaptersView()
                    case .service: ServiceView()
                    case .backup: BackupView()
                    case .activity: ActivityView()
                    case .about: ScrollView { AboutView() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                PendingBar()
            }
        }
        .onChange(of: model.selection) { _, new in
            if let new { model.lastPage[new.group] = new }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let busy = model.busy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(busy.prefix(1).uppercased() + busy.dropFirst()).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await model.refresh() }
                } label: { Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise") }
                    .help(L10n.tr("Refresh network state (⌘R)"))
            }
        }
        .sheet(isPresented: $model.showImport) { ImportRoutesSheet().environment(model) }
        .sheet(isPresented: $model.showSetup) { SetupAssistant().environment(model) }
        .sheet(item: $model.editingRule) { rule in
            RuleEditor(rule: rule).environment(model)
        }
        .alert(item: $model.alert) { info in
            Alert(title: Text(info.title), message: Text(info.message), dismissButton: .default(Text(L10n.tr("OK"))))
        }
        .task { await model.start() }
    }

    private var groupBinding: Binding<SidebarGroup?> {
        Binding(get: { (model.selection ?? .dashboard).group },
                set: { g in
                    guard let g, g != (model.selection ?? .dashboard).group else { return }
                    model.selection = model.lastPage[g] ?? g.items[0]
                })
    }

    private func badge(_ g: SidebarGroup) -> Int {
        switch g {
        case .rules: return model.pendingChanges.count + (model.automationPending ? 1 : 0)
        case .protection: return model.killSwitchPending ? 1 : 0
        case .home: return model.attentionItems.count
        default: return 0
        }
    }

    private func groupRow(_ g: SidebarGroup) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(g.title)
                Text(g.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } icon: {
            Image(systemName: g.symbol)
        }
        .padding(.vertical, 3)
        .badge(badge(g))
        .tag(g)
    }
}

/// Tabs for the pages of the current sidebar group. Hidden for groups with a single page.
struct GroupTabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.selection ?? .dashboard
        let items = current.group.items
        if items.count > 1 {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(items) { item in
                        tab(item, selected: item == current)
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
    }

    private func tab(_ item: SidebarItem, selected: Bool) -> some View {
        Button { model.selection = item } label: {
            HStack(spacing: 6) {
                Image(systemName: item.symbol).imageScale(.small)
                Text(item.tabTitle).lineLimit(1)
                if dot(item) { Circle().fill(Color.orange).frame(width: 6, height: 6) }
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .background(Capsule().fill(selected ? Color.accentColor.opacity(0.15) : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func dot(_ item: SidebarItem) -> Bool {
        switch item {
        case .rules: return !model.pendingChanges.isEmpty
        case .automation, .profiles: return model.automationPending
        case .killSwitch: return model.killSwitchPending
        default: return false
        }
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Circle().fill(serviceColor).frame(width: 8, height: 8)
                Text(serviceText).font(.caption)
            }
            if let route = model.net.internetRoute, let i = route.interface {
                HStack(spacing: 6) {
                    Image(systemName: "globe").font(.caption)
                    Text(L10n.tr("Internet via %@ (%@)", model.displayName(i), i)).font(.caption).lineLimit(1)
                }.foregroundStyle(.secondary)
            }
            if let ks = model.net.helperStatus?.killSwitch, ks.active {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(.green)
                    Text(L10n.tr("Kill switch armed")).font(.caption)
                }
            }
            Text(L10n.tr("Updated %@", model.net.takenAt.formatted(date: .omitted, time: .standard)))
                .font(.caption2).foregroundStyle(.tertiary)
            HStack(spacing: 6) {
                Text("v\(BIR.version)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("•")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button {
                    if let update = model.availableUpdate {
                        NSWorkspace.shared.open(update.downloadURL ?? update.pageURL)
                    } else {
                        Task { await model.checkForUpdates(manual: true) }
                    }
                } label: {
                    if model.checkingForUpdates {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.tr("Checking…"))
                        }
                    } else if let update = model.availableUpdate {
                        HStack(spacing: 4) {
                            Circle().fill(Color.green).frame(width: 6, height: 6)
                            Text(L10n.tr("Update %@", update.version))
                        }
                    } else {
                        Text(L10n.tr("Check Update"))
                    }
                }
                .buttonStyle(.link)
                .font(.caption2.weight(.medium))
                .foregroundStyle(model.availableUpdate != nil ? Color.green : Color.blue)
                .disabled(model.checkingForUpdates)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var serviceColor: Color {
        let s = model.net.service
        if s.daemonInstalled && s.loaded { return .green }
        if s.helperInstalled { return .yellow }
        return .secondary
    }

    private var serviceText: String {
        let s = model.net.service
        if s.daemonInstalled && s.loaded { return L10n.tr("Background service on") }
        if s.helperInstalled { return L10n.tr("Background service off") }
        return L10n.tr("Helper not installed")
    }
}

import BlueIPRouterCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.selection) {
                Section(L10n.tr("Overview")) {
                    row(.dashboard)
                    row(.connections)
                    row(.traffic)
                    row(.speedTest)
                }
                Section(L10n.tr("Routing")) {
                    row(.rules, badge: model.pendingChanges.count)
                    row(.profiles)
                    row(.killSwitch, badge: model.killSwitchPending ? 1 : 0)
                    row(.blockList)
                    row(.routes)
                    row(.pathCheck)
                    row(.dns)
                    row(.leakCheck)
                }
                Section(L10n.tr("System")) {
                    row(.adapters)
                    row(.automation, badge: model.automationPending ? 1 : 0)
                    row(.service)
                    row(.backup)
                    row(.activity)
                    row(.about)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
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
                Button {
                    Task { await model.apply() }
                } label: {
                    Label(model.hasPending ? L10n.tr("Apply (%@)", L10n.pluralChange(model.pendingCount)) : L10n.tr("Applied"),
                          systemImage: model.hasPending ? "checkmark.seal" : "checkmark.seal.fill")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .tint(model.hasPending ? .accentColor : .green)
                .disabled(!model.hasPending)
                .help(L10n.tr("Write your rules to the system and update routes (⌘↩)"))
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

    private func row(_ item: SidebarItem, badge: Int = 0) -> some View {
        Label(item.title, systemImage: item.symbol)
            .badge(badge)
            .tag(item)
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
        if s.daemonInstalled && s.loaded { return L10n.tr("Persistence on") }
        if s.helperInstalled { return L10n.tr("Persistence off") }
        return L10n.tr("Helper not installed")
    }
}

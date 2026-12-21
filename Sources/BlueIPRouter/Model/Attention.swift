import BlueIPRouterCore
import SwiftUI

/// One thing on the Home page that needs the user's attention, with the action that fixes it.
struct AttentionItem: Identifiable {
    enum Action {
        case turnOnService, updateService, downloadUpdate, open(SidebarItem)
    }

    let id: String
    var symbol: String
    var tint: Color
    var title: String
    var message: String
    var actionTitle: String
    var action: Action
}

extension AppModel {
    /// Everything that needs attention, most important first. Unapplied changes are not listed:
    /// the Apply bar at the bottom of the window shows those.
    var attentionItems: [AttentionItem] {
        var out: [AttentionItem] = []
        let s = net.service
        let needsService = workspace.rules.contains { $0.enabled && $0.persistent } || !workspace.automation.isEmpty || workspace.killSwitch.enabled
        if !s.daemonInstalled && needsService {
            out.append(AttentionItem(id: "service", symbol: "exclamationmark.triangle.fill", tint: .orange,
                                     title: L10n.tr("Background service is off"),
                                     message: L10n.tr("Your rules, triggers and kill switch will not come back after a restart or network change."),
                                     actionTitle: L10n.tr("Turn On"), action: .turnOnService))
        } else if daemonOutdated {
            out.append(AttentionItem(id: "outdated", symbol: "arrow.triangle.2.circlepath", tint: .orange,
                                     title: L10n.tr("Background service needs an update"),
                                     message: L10n.tr("The installed helper (%@) is older than this app (%@). Update it once (administrator password).", s.helperVersion ?? L10n.tr("older"), BIR.version),
                                     actionTitle: L10n.tr("Update Service"), action: .updateService))
        }
        let statuses = net.helperStatus?.rules ?? []
        let problems = statuses.filter { $0.state == .failed || $0.state == .partial }.count
        if problems > 0 {
            out.append(AttentionItem(id: "rules", symbol: "xmark.octagon.fill", tint: .red,
                                     title: L10n.tr("%@ not working", L10n.pluralRule(problems)),
                                     message: L10n.tr("Some destinations could not be routed. Open Rules to see why."),
                                     actionTitle: L10n.tr("Show Rules"), action: .open(.rules)))
        }
        if workspace.killSwitch.enabled, !killSwitchPending, net.helperStatus?.killSwitch?.active != true {
            out.append(AttentionItem(id: "ks", symbol: "hand.raised.slash.fill", tint: .red,
                                     title: L10n.tr("Kill switch is on but not active"),
                                     message: L10n.tr("Traffic is not protected right now."),
                                     actionTitle: L10n.tr("Open Kill Switch"), action: .open(.killSwitch)))
        }
        if let u = availableUpdate {
            out.append(AttentionItem(id: "update", symbol: "arrow.down.circle.fill", tint: .blue,
                                     title: L10n.tr("BlueIPRouter %@ is available", u.version),
                                     message: L10n.tr("You have %@. Download the new version and replace the app in Applications.", BIR.version),
                                     actionTitle: L10n.tr("Download"), action: .downloadUpdate))
        }
        return out
    }

    /// The VPN carrying traffic: a full-tunnel VPN, or the tunnel the default internet route uses.
    var vpnEgress: InterfaceInfo? {
        if let f = fullTunnel { return f }
        guard let i = interface(net.internetRoute?.interface) else { return nil }
        return (i.kind.isVPN || i.kind == .tunnel) ? i : nil
    }

    func perform(_ action: AttentionItem.Action) {
        switch action {
        case .turnOnService: Task { await setService(enabled: true) }
        case .updateService: Task { await apply(title: L10n.tr("update the background service")) }
        case .downloadUpdate:
            if let u = availableUpdate { NSWorkspace.shared.open(u.downloadURL ?? u.pageURL) }
        case .open(let item): selection = item
        }
    }
}

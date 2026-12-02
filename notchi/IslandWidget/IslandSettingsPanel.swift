#if canImport(ActivityKit, _version: 313.3.7)
import SwiftUI

@available(macOS 27.3, *)
struct IslandSettingsPanel: View {
    let settings: NotchiIslandSettings
    let interactive: Bool
    let sessionPage: Int
    let hasContent: Bool

    var body: some View {
        VStack(spacing: 2) {
            heading.font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if let feedback = settings.feedback {
                Text(feedback).font(.system(size: 10)).foregroundStyle(.yellow).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(settings.rows) { row in
                if let change = row.change {
                    IslandSettingControl(change: change, interactive: interactive) { rowLabel(row) }
                } else if let link = row.link {
                    if let route = NotchiIslandRoute(url: link) {
                        IslandLink(route: route, interactive: interactive) { rowLabel(row) }
                    } else {
                        Link(destination: link) { rowLabel(row) }.buttonStyle(.plain)
                    }
                } else {
                    rowLabel(row)
                }
            }
            HStack(spacing: 4) {
                if back == .close {
                    routeButton(back, symbol: "xmark", label: "Close Island")
                } else {
                    routeButton(back, symbol: "chevron.left", label: "Back")
                }
                Spacer(minLength: 4)
                if settings.pageCount > 1 {
                    if settings.index > 0 {
                        routeButton(.settings(settings.page, index: settings.index - 1, target: settings.target),
                                    symbol: "arrow.left", label: "Previous Settings Page")
                    }
                    Text("\(settings.index + 1)/\(settings.pageCount)").monospacedDigit().foregroundStyle(.secondary)
                    if settings.index + 1 < settings.pageCount {
                        routeButton(.settings(settings.page, index: settings.index + 1, target: settings.target),
                                    symbol: "arrow.right", label: "Next Settings Page")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func rowLabel(_ row: NotchiIslandSettings.Row) -> some View {
        HStack(spacing: 5) {
            if let symbol = row.symbol ?? (row.tint != nil ? "circle.fill" : nil) {
                Image(systemName: symbol)
                    .foregroundStyle(islandAccountTint(row.tint)).frame(width: 15)
                    .accessibilityHidden(true)
            }
            Text(row.title)
                .layoutPriority(1)
            Spacer(minLength: 3)
            if let value = row.value {
                Text(value).foregroundStyle(.secondary).truncationMode(.middle)
            }
            if let selected = row.selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? TerminalColors.green : .secondary)
                    .accessibilityLabel(selected ? "On" : "Off")
            } else if row.link != nil {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .minimumScaleFactor(0.83)
        .frame(maxWidth: .infinity, minHeight: 21, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func routeButton(_ route: NotchiIslandRoute, symbol: String, label: LocalizedStringResource) -> some View {
        IslandLink(route: route, interactive: interactive) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 27, height: 25).contentShape(Rectangle())
                .accessibilityLabel(Text(label))
        }
    }

    private var title: LocalizedStringResource {
        switch settings.page {
        case .root: "Settings"
        case .general: "General"
        case .sounds: "Notification Sound"
        case .customSounds, .soundDetails: "Custom Sounds"
        case .shortcuts: "Island Shortcut"
        case .retirement: "Retire Sleeping Sessions"
        case .providers: "Providers"
        case .accounts: "Claude Accounts"
        case .accountDetails: "Account Settings"
        case .accountColors: "Account Color"
        case .emotion: "Emotion Analysis"
        case .emotionModels: "Model"
        case .about: "About Notchi"
        case .terrain: "Island Background"
        case .panelSize: "Panel Size"
        case .displayOptions: "Display Options"
        case .usagePeriod: "Main Usage Bar"
        }
    }

    private var heading: Text { settings.title.map(Text.init(verbatim:)) ?? Text(title) }

    private var back: NotchiIslandRoute {
        switch settings.page {
        case .root: hasContent ? .sessions(page: sessionPage) : .close
        case .sounds, .retirement, .shortcuts: .settings(.general)
        case .customSounds: .settings(.sounds)
        case .soundDetails: .settings(.customSounds, index: settings.parentIndex ?? 0)
        case .accounts: .settings(.providers)
        case .accountDetails: .settings(.accounts, index: settings.parentIndex ?? 0)
        case .accountColors: .settings(.accountDetails, target: settings.target)
        case .emotionModels: .settings(.emotion)
        case .terrain, .panelSize, .displayOptions, .usagePeriod: .appearance
        default: .settings()
        }
    }
}

func islandAccountTint(_ value: String?) -> Color {
    switch value {
    case "orange": TerminalColors.claudeOrange
    case "blue": TerminalColors.iMessageBlue
    case "green": TerminalColors.green
    case "purple": TerminalColors.acceptEdits
    case "pink": TerminalColors.bypassPermissions
    case "teal": TerminalColors.gitBranch
    default: TerminalColors.secondaryText
    }
}
#endif

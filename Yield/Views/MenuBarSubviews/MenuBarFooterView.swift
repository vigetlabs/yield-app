import SwiftUI

struct MenuBarFooterView: View {
    let viewModel: TimeComparisonViewModel
    let onOpenSettings: () -> Void

    var body: some View {
        HStack {
            if ThemeStore.shared.theme.usesKitStyle {
                // System: the same round, padded button the header uses.
                // The bare 11pt glyph was a small target beside them.
                HeaderIconButton(systemImage: "ladybug.fill", help: "Report a bug") {
                    openBugReport()
                }
                .clipShape(RoundedRectangle(cornerRadius: YieldRadius.iconButton))
            } else {
                Button {
                    openBugReport()
                } label: {
                    Image(systemName: "ladybug.fill")
                        .font(YieldFonts.system(size: 11))
                        .foregroundStyle(YieldColors.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Report a bug")
                .accessibilityLabel("Report a bug")
            }

            Spacer()

            if ThemeStore.shared.theme.usesKitStyle {
                // System: the gear as a round, padded button matching
                // the header's, with the menu's own chrome hidden.
                Menu {
                    menuItems
                } label: {
                    // A Label, icon only: a Menu reads its label's title,
                    // and ignores an accessibility label set on it.
                    Label("Settings and Quit", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                        .font(YieldFonts.system(size: 12, weight: .semibold))
                        .foregroundStyle(YieldColors.controlAccent)
                        .frame(width: YieldDimensions.headerIconWidth, height: YieldDimensions.buttonHeight)
                        .background(YieldColors.surfaceDefault)
                        .clipShape(RoundedRectangle(cornerRadius: YieldRadius.iconButton))
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Settings, Quit")
            } else {
                Menu {
                    menuItems
                } label: {
                    Label("Settings and Quit", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                        .font(YieldFonts.system(size: 12))
                        .foregroundStyle(YieldColors.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Settings, Quit")
            }
        }
        .padding(.leading, MenuBarHeaderView.leadingInset)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            // Pull up by 1pt so this divider paints into the same pixel
            // row as the last project's bottom border (when a row sits
            // directly above) — otherwise the two adjacent 1pt borders
            // read as a 2pt double line. When the section above has no
            // border (empty state, chart tab) the divider still shows.
            Rectangle()
                .fill(YieldColors.border)
                .frame(height: 1)
                .offset(y: -1)
        }
    }

    /// Open a new GitHub issue with a body pre-populated with the
    /// app version, macOS version, last error, last refresh time,
    /// and the local log path. Without this, every report arrives
    /// blank and we have to ask the user for these details — most
    /// will skip filing.
    @ViewBuilder
    private var menuItems: some View {
        // No Refresh here any more: opening the panel already refreshes,
        // so the item only ever repeated what had just happened. The
        // one time a manual retry matters — a load that failed — the
        // error itself now carries a "Try again" (`RetryLoadButton`).
        Button("Settings…") {
            onOpenSettings()
        }

        Divider()

        Button("Quit Yield") {
            NSApplication.shared.terminate(nil)
        }
    }

    private func openBugReport() {
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?"
        let buildNumber = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let lastRefresh = viewModel.lastUpdated
            .map { ISO8601DateFormatter().string(from: $0) }
            ?? "(never)"
        let lastError = LogStore.shared.lastError ?? "(none)"
        let logPath = LogStore.shared.fileURLDescription ?? "(unavailable)"

        let body = """
        ## What happened?
        <!-- Describe what you saw, what you expected, and the steps to reproduce. -->


        ## Environment (auto-filled)
        - **Yield**: \(appVersion) (build \(buildNumber))
        - **macOS**: \(osVersion)
        - **Last refresh**: \(lastRefresh)
        - **Last error**: \(lastError)

        ## Logs
        Log file location: `\(logPath)`
        <!-- Open Settings → About → Reveal Logs in Finder, then drag-and-drop the log into this issue. -->
        """

        var components = URLComponents(string: "https://github.com/vigetlabs/yield-app/issues/new")
        components?.queryItems = [URLQueryItem(name: "body", value: body)]
        if let url = components?.url {
            NSWorkspace.shared.open(url)
        }
    }
}

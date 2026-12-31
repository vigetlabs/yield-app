import AppKit
import SwiftUI

/// An item group for grouped dropdowns (like HTML optgroup).
struct DropdownGroup {
    let label: String?
    let items: [(id: Int, title: String)]
}

/// A group of pre-composed items for `DropdownPicker.richGroups`.
struct RichDropdownGroup {
    let label: String?
    let items: [(id: Int, attributedTitle: NSAttributedString)]
}

/// A native NSPopUpButton-backed dropdown that works reliably inside MenuBarExtra panels.
/// SwiftUI Menu/Picker can drop selections due to ViewBridge disconnects in this context.
struct DropdownPicker: View {
    let label: String
    let placeholder: String
    /// SF Symbol drawn ahead of `placeholder`, the way a favorite's
    /// star leads its title.
    var placeholderSymbol: String? = nil
    var isLoading: Bool = false
    var items: [(id: Int, title: String)] = []
    var groups: [DropdownGroup]? = nil
    var selectedId: Int?
    var isDisabled: Bool = false
    /// Item ids that should render with a leading star icon — used to
    /// surface favorited tasks inline with the rest of the list.
    var favoritedIds: Set<Int> = []
    /// When true, the dropdown behaves as an action menu (pull-down)
    /// rather than a value picker (pop-up). The button's title stays
    /// pinned to `placeholder`; selecting an item just fires
    /// `onSelect` and doesn't change the displayed title.
    var isPullDown: Bool = false
    /// Groups of pre-composed attributed titles — overrides `items`
    /// when supplied. Use this when you need rich per-item rendering
    /// (multi-line, leading icons, mixed fonts) that the plain `items`
    /// API can't express. Groups are divided as in `groups`: a
    /// separator between them, and a header when one is labelled.
    var richGroups: [RichDropdownGroup]? = nil
    /// When true, an `NSMenuItem.separator()` is inserted between
    /// each item (or rich item) within a group.
    var showsItemSeparators: Bool = false
    let onSelect: (Int) -> Void

    var body: some View {
        if isLoading {
            loadingView
                .transition(.opacity)
        } else {
            NativePopUpButton(
                items: items,
                groups: groups,
                selectedId: selectedId,
                placeholder: placeholder,
                placeholderSymbol: placeholderSymbol,
                label: label,
                isDisabled: isDisabled,
                favoritedIds: favoritedIds,
                isPullDown: isPullDown,
                richGroups: richGroups,
                showsItemSeparators: showsItemSeparators,
                onSelect: onSelect
            )
            .frame(height: YieldDimensions.controlHeight)
            .background(YieldColors.surfaceDefault)
            .yieldBorder()
        }
    }

    private var loadingView: some View {
        HStack {
            HStack(spacing: 4) {
                ProgressView()
                    .scaleEffect(0.5)
                    .frame(width: 10, height: 10)
                Text("Loading...")
                    .font(YieldFonts.titleSmall)
                    .foregroundStyle(YieldColors.textSecondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: YieldDimensions.controlHeight)
        .accessibilityLabel(label)
        .background(YieldColors.surfaceDefault)
        .yieldBorder()
    }
}

// MARK: - NSPopUpButton Wrapper

private struct NativePopUpButton: NSViewRepresentable {
    let items: [(id: Int, title: String)]
    let groups: [DropdownGroup]?
    let selectedId: Int?
    let placeholder: String
    let placeholderSymbol: String?
    let label: String
    let isDisabled: Bool
    let favoritedIds: Set<Int>
    let isPullDown: Bool
    let richGroups: [RichDropdownGroup]?
    let showsItemSeparators: Bool
    let onSelect: (Int) -> Void

    /// Build a menu-item attributed title with a leading star glyph
    /// when `isFavorited`. Inlining the star as a text attachment lets
    /// us match the text color (`.labelColor` adapts across light and
    /// dark) and nudge the baseline so it aligns with the text's cap
    /// height rather than sitting low on the line — controls the
    /// `NSMenuItem.image` API doesn't expose. The same attributed
    /// title is rendered both in the open menu and in the closed
    /// popup's selected state.
    private static func attributedTitle(for title: String, font: NSFont, isFavorited: Bool) -> NSAttributedString {
        attributedTitle(for: title, font: font, symbol: isFavorited ? ("star.fill", "Favorite") : nil)
    }

    /// `title` led by `symbol` (an SF Symbol name and its accessibility
    /// description), or plain when there is none.
    private static func attributedTitle(
        for title: String,
        font: NSFont,
        symbol: (name: String, description: String)?
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if let symbol, let icon = symbolIcon(symbol.name, description: symbol.description, forFont: font) {
            let attachment = NSTextAttachment()
            attachment.image = icon
            let glyphSize = font.pointSize
            // Negative y lowers the attachment below the baseline. The
            // SF Symbol star occupies its full bounds, but visually
            // reads as sitting above the text baseline at y: 0; -1pt
            // drops it to align with the cap-to-baseline span of the
            // surrounding text.
            attachment.bounds = NSRect(x: 0, y: -1, width: glyphSize, height: glyphSize)
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: "  ", attributes: [.font: font]))
        }
        result.append(NSAttributedString(string: title, attributes: [.font: font]))
        return result
    }

    /// A group's label: disabled, so it reads as a heading and can't
    /// be picked.
    private static func headerItem(_ label: String, font: NSFont) -> NSMenuItem {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(
            // System writes group names as it writes client names
            // everywhere else: in their own case.
            string: ThemeStore.shared.theme.usesKitStyle ? label : label.uppercased(),
            attributes: [
                .font: font,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        item.isEnabled = false
        item.tag = -1
        return item
    }

    private static func symbolIcon(_ name: String, description: String, forFont font: NSFont) -> NSImage? {
        let glyphSize = font.pointSize
        let config = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
            .applying(.init(paletteColors: [.labelColor]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(config)
        image?.size = NSSize(width: glyphSize, height: glyphSize)
        return image
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSView {
        let container = ClickForwardingView()

        // Popup button. Pull-down mode pins the title to the first
        // menu item permanently; pop-up mode updates the title to
        // reflect the selected item.
        let popup = NSPopUpButton(frame: .zero, pullsDown: isPullDown)
        popup.bezelStyle = .inline
        popup.isBordered = false
        popup.font = YieldFonts.nsTitle(12)
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.itemSelected(_:))
        popup.translatesAutoresizingMaskIntoConstraints = false
        (popup.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
        // Accessibility: set the label for screen readers
        popup.setAccessibilityLabel(label)
        container.addSubview(popup)

        NSLayoutConstraint.activate([
            // Let the popup take its intrinsic ~22pt height and center
            // vertically in the 32pt container so the text reads as
            // centered. Stretching top-to-bottom shifted the text up
            // because `.inline + bordered: false` draws the title at
            // the popup's baseline, not the stretched frame's center.
            // ClickForwardingView already forwards clicks from the
            // padding strips, so we don't need the popup to fill.
            popup.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            popup.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            // Nudged down 1pt — the popup's intrinsic baseline still
            // reads slightly above the visual center of the 32pt
            // container, so a small offset lands the title where the
            // eye expects it.
            popup.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: 1),
        ])

        context.coordinator.popup = popup
        container.popup = popup

        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let popup = context.coordinator.popup else { return }
        context.coordinator.onSelect = onSelect
        // Fonts are themed; a theme change re-runs update, so re-apply
        // here rather than only at creation.
        popup.font = YieldFonts.nsTitle(12)
        popup.isEnabled = !isDisabled
        popup.setAccessibilityLabel(label)

        // The menu is rebuilt only when what it shows has changed. This
        // runs on every pass of the form's body, which is every
        // keystroke in the notes and time fields, and it used to throw
        // away and rebuild every item (attributed titles and symbol
        // images included) each time.
        let content = MenuContent(
            items: items.map { MenuContent.Item(id: $0.id, title: $0.title) },
            groups: groups?.map { group in
                MenuContent.Group(label: group.label, items: group.items.map { .init(id: $0.id, title: $0.title) })
            },
            richGroups: richGroups?.map { group in
                MenuContent.RichGroup(label: group.label, ids: group.items.map(\.id), titles: group.items.map(\.attributedTitle))
            },
            placeholder: placeholder,
            placeholderSymbol: placeholderSymbol,
            favoritedIds: favoritedIds,
            showsItemSeparators: showsItemSeparators,
            menuFont: YieldFonts.nsTitle(12),
            headerFont: YieldFonts.nsLabel(10, weight: .semibold),
            kitStyle: ThemeStore.shared.theme.usesKitStyle
        )
        guard content != context.coordinator.builtContent else {
            select(in: popup)
            return
        }
        context.coordinator.builtContent = content

        popup.removeAllItems()

        // Respect our manual `isEnabled = false` on group-header items. Without this,
        // NSMenu re-enables items via target/action validation and client headers
        // become selectable.
        popup.menu?.autoenablesItems = false

        let menuFont = YieldFonts.nsTitle(12)
        let headerFont = YieldFonts.nsLabel(10, weight: .semibold)

        // Add placeholder
        popup.addItem(withTitle: placeholder)
        popup.menu?.items.first?.tag = -1

        if let groups {
            // Grouped mode
            for (index, group) in groups.enumerated() {
                // Add separator before each group (except the first)
                if index > 0 {
                    popup.menu?.addItem(.separator())
                }

                if let groupLabel = group.label {
                    popup.menu?.addItem(Self.headerItem(groupLabel, font: headerFont))
                }

                // Group items (indented)
                for item in group.items {
                    let menuItem = NSMenuItem()
                    menuItem.attributedTitle = Self.attributedTitle(
                        for: item.title,
                        font: menuFont,
                        isFavorited: favoritedIds.contains(item.id)
                    )
                    menuItem.tag = item.id
                    menuItem.indentationLevel = group.label != nil ? 1 : 0
                    popup.menu?.addItem(menuItem)
                }
            }
        } else if let richGroups {
            // Rich mode — caller composed attributed titles per item.
            for (groupIndex, group) in richGroups.enumerated() where !group.items.isEmpty {
                if groupIndex > 0, popup.menu?.items.count ?? 0 > 1 {
                    popup.menu?.addItem(.separator())
                }
                if let groupLabel = group.label {
                    popup.menu?.addItem(Self.headerItem(groupLabel, font: headerFont))
                }
                for (index, item) in group.items.enumerated() {
                    if showsItemSeparators, index > 0 {
                        popup.menu?.addItem(.separator())
                    }
                    let menuItem = NSMenuItem()
                    menuItem.attributedTitle = item.attributedTitle
                    menuItem.tag = item.id
                    popup.menu?.addItem(menuItem)
                }
            }
        } else {
            // Flat mode
            for (index, item) in items.enumerated() {
                if showsItemSeparators, index > 0 {
                    popup.menu?.addItem(.separator())
                }
                popup.addItem(withTitle: item.title)
                popup.lastItem?.tag = item.id
                popup.lastItem?.attributedTitle = Self.attributedTitle(
                    for: item.title,
                    font: menuFont,
                    isFavorited: favoritedIds.contains(item.id)
                )
            }
        }

        // Style placeholder
        popup.menu?.items.first?.attributedTitle = Self.attributedTitle(
            for: placeholder,
            font: menuFont,
            symbol: placeholderSymbol.map { ($0, "") }
        )

        select(in: popup)
    }

    /// Show `selectedId` as the popup's selection (the placeholder when
    /// there is none).
    private func select(in popup: NSPopUpButton) {
        if let selectedId {
            let index = popup.indexOfItem(withTag: selectedId)
            if index >= 0, popup.indexOfSelectedItem != index {
                popup.selectItem(at: index)
            }
        } else if popup.indexOfSelectedItem != 0 {
            popup.selectItem(at: 0)
        }
    }

    /// Everything the menu's items are built from, to tell whether a
    /// built menu is still right.
    struct MenuContent: Equatable {
        struct Item: Equatable { let id: Int; let title: String }
        struct Group: Equatable { let label: String?; let items: [Item] }
        struct RichGroup: Equatable { let label: String?; let ids: [Int]; let titles: [NSAttributedString] }
        let items: [Item]
        let groups: [Group]?
        let richGroups: [RichGroup]?
        let placeholder: String
        let placeholderSymbol: String?
        let favoritedIds: Set<Int>
        let showsItemSeparators: Bool
        let menuFont: NSFont
        let headerFont: NSFont
        let kitStyle: Bool
    }

    /// Container view that forwards clicks in its padding strips to the embedded
    /// popup button — without this, ~8pt strips on the left/right and any area
    /// outside the popup's intrinsic bounds aren't clickable.
    class ClickForwardingView: NSView {
        weak var popup: NSPopUpButton?

        override func mouseDown(with event: NSEvent) {
            guard let popup, popup.isEnabled else {
                super.mouseDown(with: event)
                return
            }
            popup.performClick(nil)
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .arrow)
        }
    }

    class Coordinator {
        var onSelect: (Int) -> Void
        weak var popup: NSPopUpButton?
        var builtContent: MenuContent?

        init(onSelect: @escaping (Int) -> Void) {
            self.onSelect = onSelect
        }

        @objc func itemSelected(_ sender: NSPopUpButton) {
            let tag = sender.selectedItem?.tag ?? -1
            guard tag >= 0 else { return }
            onSelect(tag)
        }
    }
}

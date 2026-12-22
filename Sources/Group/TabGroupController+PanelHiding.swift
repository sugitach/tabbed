import AppKit

/// Temporarily hides every tab strip. Grouped windows are never touched.
extension TabGroupController {
    var areTabsHidden: Bool { tabsHiddenByMenu || tabsHiddenByHold }

    func setTabsHiddenByMenu(_ hidden: Bool) {
        guard !isStopping, tabsHiddenByMenu != hidden else { return }
        updateTabsHidden { tabsHiddenByMenu = hidden }
        onTabsHiddenByMenuChanged?(hidden)
    }

    func keyboardShortcutToggleTabsHidden() {
        setTabsHiddenByMenu(!tabsHiddenByMenu)
    }

    func keyboardShortcutHoldTabsHidden(_ held: Bool) {
        guard tabsHiddenByHold != held else { return }
        updateTabsHidden { tabsHiddenByHold = held }
    }

    private func updateTabsHidden(_ change: () -> Void) {
        let wasHidden = areTabsHidden
        change()
        guard areTabsHidden != wasHidden else { return }
        if areTabsHidden {
            for group in groups { group.panel.hideCollapsed() }
            return
        }
        // During a display transition, settlement lays out and shows the strips.
        guard !isStopping, !deferDisplayLayout() else { return }
        for group in groups where isGroupOnActiveSpace(group) { positionPanel(for: group) }
        syncPanelZOrderWithFrontmostGroupSoon()
    }
}

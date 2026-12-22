import AppKit
import ApplicationServices

extension TabGroupController {
    func observeWindows(in group: TabGroup) {
        for window in group.windows {
            observer.observe(window)
        }
        updateWindowLifecycleMonitoring()
    }

    func handleWindowNotification(id: WindowID, notification: String) {
        WindowDiagnostics.record(.init(event: .notificationReceived, windowID: id,
            applyingLayout: isApplyingLayout, notification: WindowDiagnostics.notification(notification)))
        guard !isStopping else {
            WindowDiagnostics.record(.init(event: .notificationIgnored, windowID: id, reason: .stopping))
            return
        }
        // AX setters can pump the run loop. Retry lifecycle changes after layout.
        if isApplyingLayout,
           notification == kAXUIElementDestroyedNotification || notification == kAXWindowMiniaturizedNotification || notification == kAXWindowDeminiaturizedNotification {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.handleWindowNotification(id: id, notification: notification)
            }
            return
        }
        guard !isApplyingLayout else {
            WindowDiagnostics.record(.init(event: .notificationIgnored, windowID: id, reason: .applyingLayout))
            return
        }
        guard let group = group(containing: id) else {
            WindowDiagnostics.record(.init(event: .notificationIgnored, windowID: id, reason: .unmanaged))
            return
        }

        switch notification {
        case kAXUIElementDestroyedNotification:
            remove(id, from: group, keepWindowObserved: false)

        case kAXWindowMiniaturizedNotification:
            guard let window = group.windows.first(where: { $0.id == id }),
                  !window.minimizedByTabbed, engine.isMinimized(of: window) == true else { return }
            // Preserve the previous behavior for a user's explicit minimize.
            remove(id, from: group, keepWindowObserved: false)

        case kAXWindowDeminiaturizedNotification:
            guard !deferDisplayLayout(),
                  let window = group.windows.first(where: { $0.id == id }),
                  window.minimizedByTabbed, engine.isMinimized(of: window) == false else { return }
            window.minimizedByTabbed = false
            // A Dock restore of an inactive member is an explicit tab selection.
            if group.activeWindow?.id != id { selectTab(id, in: group) }

        case kAXMovedNotification, kAXResizedNotification:
            guard !deferDisplayLayout() else { return }
            guard group.activeWindow?.id == id,
                  isGroupOnActiveSpace(group) else {
                WindowDiagnostics.record(.init(event: .notificationIgnored, windowID: id,
                    groupID: group.id, activeWindowID: group.activeWindow?.id,
                    reason: group.activeWindow?.id != id ? .inactive : .wrongSpace))
                return
            }
            guard let frame = engine.frame(of: group.windows[group.activeIndex]) else {
                WindowDiagnostics.record(.init(event: .notificationIgnored, windowID: id,
                    groupID: group.id, reason: .unavailable))
                return
            }
            WindowDiagnostics.record(.init(event: .frameAdopted, windowID: id,
                groupID: group.id, activeWindowID: group.activeWindow?.id,
                groupFrame: WindowDiagnostics.frame(group.contentFrame),
                axFrame: WindowDiagnostics.frame(frame), source: .accessibility))
            beginTrackingActiveMove(for: group)
            adoptTrackedFrame(frame, for: group)

        default:
            break
        }
    }

    func beginTrackingActiveMove(for group: TabGroup) {
        guard !isStopping, !deferDisplayLayout() else { return }
        if activeMoveGroup !== group || activeMoveOriginWindowID != group.activeWindow?.id {
            endTrackingActiveMove()
        }
        activeMoveGroup = group
        activeMoveOriginWindowID = group.activeWindow?.id
        WindowDiagnostics.record(.init(event: .trackingBegin, groupID: group.id,
            activeWindowID: group.activeWindow?.id, trackingWindowID: activeMoveOriginWindowID))
        guard activeMoveTimer == nil else { return }
        activeMoveDeadline = Date().addingTimeInterval(0.1)
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickActiveMove() }
        }
        activeMoveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func adoptTrackedFrame(_ frame: CGRect, for group: TabGroup) {
        guard !deferDisplayLayout() else { return }
        if frame != group.contentFrame {
            // Reset only on real geometry changes: duplicate AX notifications
            // must not prevent the panel from returning after motion stops.
            activeMoveDeadline = Date().addingTimeInterval(0.1)
            if frame.origin != group.contentFrame.origin, !group.isPanelHiddenForMove {
                group.isPanelHiddenForMove = true
                group.panel.hide(animated: false)
            }
        }
        group.contentFrame = frame
        if !group.isPanelHiddenForMove { positionPanel(for: group) }
    }

    func tickActiveMove() {
        guard !isStopping, !deferDisplayLayout() else { return }
        guard let group = activeMoveGroup, let active = group.activeWindow,
              groups.contains(where: { $0 === group }),
              active.id == activeMoveOriginWindowID else {
            endTrackingActiveMove()
            return
        }
        let cgFrame = engine.windowServerFrame(of: active.id)
        let axFrame = cgFrame == nil ? engine.frame(of: active) : nil
        guard let frame = cgFrame ?? axFrame else {
            endTrackingActiveMove()
            return
        }
        WindowDiagnostics.record(.init(event: .trackingSample, windowID: active.id, pid: active.pid,
            groupID: group.id, activeWindowID: active.id, trackingWindowID: activeMoveOriginWindowID,
            groupFrame: WindowDiagnostics.frame(group.contentFrame),
            axFrame: WindowDiagnostics.frame(axFrame), cgFrame: WindowDiagnostics.frame(cgFrame),
            source: cgFrame == nil ? .accessibility : .windowServer))
        // Sample before testing the deadline, so a delayed tick cannot briefly
        // show the panel while the window has continued moving.
        adoptTrackedFrame(frame, for: group)
        if Date() >= activeMoveDeadline { endTrackingActiveMove() }
    }

    func endTrackingActiveMove(restorePanel: Bool = true) {
        WindowDiagnostics.record(.init(event: .trackingEnd, groupID: activeMoveGroup?.id,
            activeWindowID: activeMoveGroup?.activeWindow?.id, trackingWindowID: activeMoveOriginWindowID))
        activeMoveTimer?.invalidate()
        activeMoveTimer = nil
        let group = activeMoveGroup
        activeMoveGroup = nil
        activeMoveOriginWindowID = nil
        guard let group else { return }
        let wasHidden = group.isPanelHiddenForMove
        group.isPanelHiddenForMove = false
        guard restorePanel, wasHidden, !isStopping,
              groups.contains(where: { $0 === group }),
              isGroupOnActiveSpace(group) else { return }
        positionPanel(for: group)
        if !areTabsHidden { group.panel.show() }
        reassertPanelZOrder(for: group)
        syncPanelZOrderWithFrontmostGroupSoon()
    }
}

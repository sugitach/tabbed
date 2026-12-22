import Foundation
import CoreGraphics
@MainActor func fixture() -> (Controller, Group) {
    let c = Controller()
    let g = Group([Window(1,100),Window(2,100)],CGRect(x:100,y:200,width:640,height:480))
    c.groups=[g]
    c.engine.frames=[1:g.contentFrame,2:CGRect(x:1439,y:-679,width:1100,height:720)]
    return (c,g)
}
MainActor.assumeIsolated {
    do {
        let (c,g)=fixture(); c.applyLayout(for:g)
        assert(g.panel.visible && g.panel.relativeTo==1)
        print("PASS: panel is anchored after show resets ordering")
    }
    do {
        let (c,g)=fixture(); c.reassertPanelZOrder(for:g)
        assert(g.panel.relativeTo==1)
        print("PASS: background group ordering targets its own window")
    }
    do {
        let (c,g)=fixture(); WindowServerSnapshot.ids=[1,900]; c.engine.frontmost=1
        c.reassertPanelZOrder(for:g)
        assert(g.panel.forcedFront==1 && g.panel.relativeTo==1)
        WindowServerSnapshot.ids=[900,1]; c.reassertPanelZOrder(for:g)
        assert(g.panel.forcedFront==1)
        WindowServerSnapshot.ids=[99,1,900]; c.engine.frontmost=99
        c.reassertPanelZOrder(for:g)
        assert(g.panel.forcedFront==1 && g.panel.relativeTo==1)
        WindowServerSnapshot.ids=[]
        print("PASS: buried frontmost strip gets fallback; background and already-front strips do not")
    }
    do {
        DispatchQueue.main.drain()
        let (c,g)=fixture()
        WindowServerSnapshot.ids=[900,1]; c.engine.frontmost=1
        c.reassertPanelZOrder(for:g)
        c.syncPanelZOrderWithFrontmostGroupSoon()
        c.syncPanelZOrderWithFrontmostGroupSoon()
        // Simulate the destination app raising its window after our initial order.
        WindowServerSnapshot.ids=[1,900]
        DispatchQueue.main.drain()
        assert(c.syncCount==6 && g.panel.forcedFront>0 && g.panel.relativeTo==1)
        WindowServerSnapshot.ids=[] // Earlier generation has no effect.
        print("PASS: delayed order checks coalesce ")
    }
    do {
        DispatchQueue.main.drain()
        let (c,g)=fixture()
        WindowServerSnapshot.ids=[1,900]; c.engine.frontmost=1
        // No focus/activation notification: a plain content click alone repairs.
        c.mouseInteractionDidOccur()
        DispatchQueue.main.drain()
        assert(c.syncCount==6 && g.panel.forcedFront>0 && g.panel.relativeTo==1)
        print("PASS: ordinary clicks schedule panel repair without focus notifications ")
    }
    do {
        DispatchQueue.main.drain()
        let c=Controller(), a=Window(1,10), b=Window(2,10)
        let frame=CGRect(x:200,y:100,width:700,height:500)
        c.engine.frames=[1:frame,2:frame]; c.engine.frontmost=2
        var previous: Group?
        for _ in 0..<3 {
            // Ordering initially succeeds; a later native raise buries the new
            // panel, without any further click, move, or activation callback.
            WindowServerSnapshot.ids=[900,2]
            c.formGroup(dragged:b,target:a)
            let group=c.groups[0]
            assert(group !== previous && group.panel.visible)
            let writes=c.engine.writes.count
            WindowServerSnapshot.ids=[2,900]
            DispatchQueue.main.drain()
            assert(group.panel.forcedFront>0 && group.panel.relativeTo==2,
                   "New/recreated group must recover from a delayed native raise")
            assert(c.engine.writes.count==writes, "Order repair must not move content windows")
            c.dissolve(group)
            assert(c.groups.isEmpty && !group.panel.visible)
            previous=group
        }
        WindowServerSnapshot.ids=[]
        print("PASS: grouping and repeated dissolve/regroup repair a delayed raise without further input or window movement")
    }
    do {
        let (c,g)=fixture(); g.spaceID=6
        c.engine.activeSpaces=[3,6]
        c.engine.spaces[1]=6
        assert(c.isGroupOnActiveSpace(g), "A group on another display's current Space is visible")
        // Restoring a parked window can change its live Space after the group
        // captured its original target. Follow that window, not the old ID.
        c.engine.spaces[1]=3
        assert(c.isGroupOnActiveSpace(g))
        c.engine.activeSpaces=[4,6]
        assert(!c.isGroupOnActiveSpace(g), "A stale group Space cannot keep the panel on another desktop")
        c.engine.spaces[1]=nil
        assert(c.isGroupOnActiveSpace(g), "Unavailable live identity falls back to the remembered Space")
        c.engine.activeSpaces=[4]
        assert(!c.isGroupOnActiveSpace(g))
        c.engine.activeSpaces=nil
        assert(c.isGroupOnActiveSpace(g), "An unavailable Space query must retain the existing permissive fallback")
        print("PASS: group visibility covers every display, follows live Space identity, and respects desktop switches")
    }
    do {
        DispatchQueue.main.drain()
        let (c,g)=fixture()
        let other=Group([Window(3,200),Window(4,200)],CGRect(x:10,y:20,width:400,height:300))
        c.groups.append(other)
        for group in c.groups { c.applyLayout(for:group) }
        DispatchQueue.main.drain()
        var states: [Bool]=[]
        c.onTabsHiddenByMenuChanged={ states.append($0) }
        let writes=c.engine.writes.count
        @MainActor func visible() -> [Bool] { c.groups.map { $0.panel.visible } }
        assert(visible()==[true,true])
        c.keyboardShortcutHoldTabsHidden(true)
        assert(visible()==[false,false])
        c.keyboardShortcutToggleTabsHidden()
        c.keyboardShortcutHoldTabsHidden(false)
        assert(visible()==[false,false], "Releasing the key must respect the checked menu item")
        c.keyboardShortcutHoldTabsHidden(true)
        c.setTabsHiddenByMenu(false)
        assert(visible()==[false,false], "Unchecking the menu item must respect the held key")
        c.keyboardShortcutHoldTabsHidden(false)
        assert(visible()==[true,true] && states==[true,false])
        assert(g.panel.relativeTo==1 && other.panel.relativeTo==3)
        assert(c.engine.writes.count==writes, "Hiding tabs must not touch content windows")
        print("PASS: hold and menu hide every strip independently without touching windows")
    }
    do {
        DispatchQueue.main.drain()
        let (c,g)=fixture(); c.applyLayout(for:g); c.setTabsHiddenByMenu(true)
        // Every path which normally shows or reorders a strip.
        c.selectTab(2,in:g); DispatchQueue.main.drain()
        assert(g.activeIndex==1 && !g.panel.visible, "Tab switching works while strips stay hidden")
        c.mouseInteractionDidOccur(); DispatchQueue.main.drain()
        WindowServerSnapshot.ids=[2,900]; c.engine.frontmost=2
        c.reassertPanelZOrder(for:g)
        WindowServerSnapshot.ids=[]
        assert(!g.panel.visible && g.panel.forcedFront==0)
        let moved=g.contentFrame.offsetBy(dx:50,dy:30)
        c.beginTrackingActiveMove(for:g); c.adoptTrackedFrame(moved,for:g)
        c.endTrackingActiveMove(); DispatchQueue.main.drain()
        assert(!g.panel.visible, "Finishing a window move must not reveal strips")
        c.formGroup(dragged:Window(6,300),target:Window(1,100)); DispatchQueue.main.drain()
        c.engine.frames[7]=moved
        c.formGroup(dragged:Window(8,300),target:Window(7,300)); DispatchQueue.main.drain()
        assert(c.groups.count==2 && c.groups.allSatisfy { !$0.panel.visible }, "New groups start hidden")
        c.setTabsHiddenByMenu(false)
        assert(c.groups.allSatisfy { $0.panel.visible && $0.panel.frame==$0.stripFrame })
        print("PASS: strips stay hidden through switches, clicks, moves and grouping, then return in place")
    }
    do {
        DispatchQueue.main.drain()
        let (c,g)=fixture(); c.applyLayout(for:g)
        c.engine.activeSpaces=[1]; c.engine.spaces=[1:2]
        c.setTabsHiddenByMenu(true); c.setTabsHiddenByMenu(false)
        assert(!g.panel.visible, "Strips on another Space stay hidden")
        c.engine.activeSpaces=nil
        c.setTabsHiddenByMenu(true); c.displayTransitionPending=true; c.setTabsHiddenByMenu(false)
        assert(!g.panel.visible, "Display settlement owns strips until it finishes")
        c.displayTransitionPending=false; c.applyLayout(for:g)
        assert(g.panel.visible)
        c.keyboardShortcutHoldTabsHidden(true); c.isStopping=true; c.keyboardShortcutHoldTabsHidden(false)
        assert(!g.panel.visible, "Quit must not show strips again")
        print("PASS: unhide respects Spaces, display transitions and Quit")
    }
    print("TOPIC_RESULT: 10 cases; simulated OS boundaries")
}

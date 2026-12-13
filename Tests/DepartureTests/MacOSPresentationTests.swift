//
//  Copyright (c) 2026 @mtzaquia
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import os
import RouteDomainFixtures
@testable import Departure

@MainActor
// Window startup can block the main actor long enough to exhaust unrelated unit-test
// polling windows. Run this suite separately with DEPARTURE_RUN_HOSTED_UI_TESTS=1
// and --filter MacOSPresentationTests.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DEPARTURE_RUN_HOSTED_UI_TESTS"] == "1"))
struct MacOSPresentationTests {
    @Test func implicitRouterCompilesItsMapOnceAcrossParentRedraws() async throws {
        let hashCalls = OSAllocatedUnfairLock(initialState: 0)
        let routes = RootRouteMap {
            testPush(testDestination(SettingsRoute.self)) {
                Branches { Branch(MacOSMapCompilationProbe(hashCalls: hashCalls)) {} }
            }
        }
        let control = MacOSRouterRedrawControl()
        let host = MacOSRedrawingRouterHost(routes: routes, control: control)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }

        try #require(await waitUntil { control.renderedRevision == 0 })
        let engine = try #require(control.engine)
        let initialHashCalls = hashCalls.withLock { $0 }
        // The probe branch belongs to an unpresented destination. Compiling its
        // definitions hashes the key without installing or navigating its branch.
        try #require(initialHashCalls > 0)

        for revision in 1...3 {
            control.revision = revision
            try #require(await waitUntil { control.renderedRevision == revision })
            #expect(control.engine === engine)
            #expect(hashCalls.withLock { $0 } == initialHashCalls)
        }
    }

#if DEBUG
    @Test func withRouterTracesItsAdoptedMapOnFirstAppearanceWithoutBuildingDestinations() async throws {
        let previous = Departure.debug
        defer { Departure.debug = previous }
        Departure.debug = .trace
        let owner = RootRouter()
        var builds = 0
        let routes = RootRouteMap {
            Sheet(DomainOnlyRoute.self)
        } destinations: {
            RouteDestination(DomainOnlyRoute.self) { _, _ in
                builds += 1
                return EmptyView()
            }
        }
        let host = WithRouter(routes: routes, router: owner) { Text("Trace adoption") }
        #expect(!owner.engine.hasTracedMapAdoption)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }
        try #require(await waitUntil { owner.engine.hasTracedMapAdoption })
        #expect(builds == 0)
        #expect(!owner.engine.traceMapAdoption())
        window.contentView = NSHostingView(rootView: WithRouter(routes: routes, router: owner) { Text("Rebuilt") })
        #expect(!owner.engine.traceMapAdoption())
        #expect(builds == 0)
    }
#endif

    @Test func multipleHookBuildersComposePayloadKeysAndRecoverFromDuplicates() async throws {
        let owner = RootRouter()
        let engine = owner.engine
        let control = MacOSHookCompositionControl()
        let host = WithRouter(routes: RootRouteMap { testSheet(RouteDestination(LoginRoute.self) { _, _ in Text("Login") }) }, router: owner) {
            MacOSHookCompositionRoot(control: control)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }
        let stringKey = HookDeclarationIdentity.unwindHandler(ObjectIdentifier(LoginRoute.self), payload: ObjectIdentifier(String.self))
        let intKey = HookDeclarationIdentity.unwindHandler(ObjectIdentifier(LoginRoute.self), payload: ObjectIdentifier(Int.self))
        try #require(await waitUntil {
            engine.root.hookBinding(for: stringKey, in: engine.tree)?.declaration != nil
                && engine.root.hookBinding(for: intKey, in: engine.tree)?.declaration != nil
        })
        for payload in ["first", 7] as [Any] {
            await owner.current.present(LoginRoute())
            #expect(await owner.current.unwind(.current, payload: payload))
        }
        #expect(control.events == ["string:first", "int:7"])
        control.duplicate = true
        try #require(await waitUntil {
            if case .conflict? = engine.root.hookBinding(for: stringKey, in: engine.tree) { return true }
            return false
        })
        await owner.current.present(LoginRoute())
        #expect(await owner.current.unwind(.current, payload: "blocked"))
        #expect(control.events == ["string:first", "int:7"])
        control.duplicate = false
        try #require(await waitUntil { engine.root.hookBinding(for: stringKey, in: engine.tree)?.declaration != nil })
        await owner.current.present(LoginRoute())
        #expect(await owner.current.unwind(.current, payload: "restored"))
        #expect(control.events == ["string:first", "int:7", "string:restored"])
    }

    @Test func modalUnwindWaitsForNativeDismissalCompletion() async throws {
        let owner = RootRouter()
        let host = WithRouter(routes: RootRouteMap {
            testSheet(RouteDestination(SettingsRoute.self) { _, _ in Text("Native modal") })
        }, router: owner) { Text("Root") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }
        try #require(await waitUntil { owner.engine.root.lifecycle.isInstalled })
        await owner.current.present(SettingsRoute())
        let modal = try #require(owner.engine.tree.rootPath.last)
        try #require(await waitUntil { modal.lifecycle.isInstalled && window.attachedSheet != nil })
        #expect(await owner.current.unwind(.current))
        #expect(owner.engine.tree.rootPath.isEmpty)
        #expect(window.attachedSheet == nil)
        #expect(!owner.engine.isNavigating)
    }

    @Test func branchLocalDeclarationsRemainAttachedToTheirBranch() async throws {
        let router = RootRouter()
        let host = WithRouter(routes: RootRouteMap { Branches { Branch("detail") { testPush(RouteDestination(MacOSPresentingRoute.self) { route, _ in route.destination() }) } } }, router: router) {
            Text("Branch content")
                .routing()
                .routing("detail")
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }

        try #require(await waitUntil {
            router.engine.root.branchScopes["detail"]?
                .definitions.routeBinding(for: MacOSPresentingRoute.self) != nil
        })
        #expect(router.engine.root.definitions.routeBinding(for: MacOSPresentingRoute.self) == nil)
    }

    @Test func nonDeparturePresentationCannotReplacePresentingBranchDeclarations() async throws {
        let router = RootRouter()
        let control = MacOSLegacyPresentationControl()
        let host = WithRouter(routes: RootRouteMap { testPush(RouteDestination(MacOSPresentingRoute.self) { route, _ in route.destination() }) }, router: router) {
            MacOSLegacyPresentationHost(control: control)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }

        try #require(await waitUntil {
            router.engine.root.definitions.routeBinding(for: MacOSPresentingRoute.self) != nil
        })

        control.showsSheet = true
        try #require(await waitUntil { window.attachedSheet != nil })

        #expect(router.engine.root.definitions.routeBinding(for: MacOSPresentingRoute.self) != nil)
        #expect(router.engine.root.definitions.routeBinding(for: MacOSPresentedOnlyRoute.self) == nil)
        #expect(router.engine.root.hookBinding(
            for: .actionInterceptor(ObjectIdentifier(ContextProbeAction.self)), in: router.engine.tree
        ) == nil)
        #expect(router.engine.root.branchScopes["home"] == nil)

        control.showsSheet = false
        try #require(await waitUntil { window.attachedSheet == nil })
        #expect(router.engine.root.definitions.routeBinding(for: MacOSPresentingRoute.self) != nil)
    }

    @Test func replacementPreservesBranchIdentityAndContextualDestination() async throws {
        let router = RootRouter()
        let engine = router.engine
        let recorder = MacOSScopeRecorder()
        let destinationRecorder = MacOSScopeRecorder()
        let host = WithRouter(routes: RootRouteMap { Branches(concurrent: true) { Branch("detail") {
            testReplace(RouteDestination(MacOSScopedReplacementRoute.self) { route, context in
                let _ = #expect(context.router == context.environment.router)
                let _ = #expect(context.environment.routePresentation.effectivePresentationStyle == .replace)
                route.destination()
            })
        } } }, router: router) {
            MacOSScopeReader(recorder: recorder)
                .routing("detail")
                .routing()
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }

        try #require(await waitUntil { engine.root.branchScopes["detail"] != nil && recorder.scope != nil })
        let branch = try #require(engine.root.branchScopes["detail"])
        #expect(branch.parent === engine.root)
        #expect(recorder.scope === branch)
        #expect(recorder.router == Router(engine: engine, scope: branch))

        await router.current.branch("detail").present(MacOSScopedReplacementRoute(recorder: destinationRecorder))
        let selected = try #require(branch.path.last)
        try #require(await waitUntil { destinationRecorder.scope === selected && destinationRecorder.isVisible })
        #expect(destinationRecorder.router == Router(engine: engine, scope: selected))
        #expect(engine.root.branchScopes["detail"] === branch)
        #expect(branch.routeAttachments.count == 1)
    }

    @Test func inlineReplacementNeedsNoNavigationStackAndKeepsItsDeclarationHost() async throws {
        let router = RootRouter()
        let recorder = MacOSInlineRecorder()
        let control = MacOSInlineControl()
        let host = WithRouter(routes: RootRouteMap { testReplace(RouteDestination(MacOSInlineRoute.self) { route, _ in route.destination() }) }, router: router) {
            MacOSInlinePlaceholder(control: control)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }

        let installed = await waitUntil { !router.engine.root.routeAttachments.isEmpty }
        try #require(installed)
        await router.current.present(MacOSInlineRoute(number: 1, recorder: recorder))
        let first = await waitUntil { recorder.number == 1 }
        try #require(first)
        await router.current.present(MacOSInlineRoute(number: 2, recorder: recorder))
        let second = await waitUntil { recorder.number == 2 }
        try #require(second)
        #expect(router.engine.root.routeAttachments.count == 1)
        #expect(router.engine.tree.rootPath.count == 1)
        #expect(window.attachedSheet == nil)
        control.isEnabled = false
        #expect(router.engine.tree.rootPath.count == 1)
        #expect(recorder.number == 2)
        #expect(router.engine.root.routeAttachments.count == 1)
        control.isEnabled = true
        let restored = await waitUntil { router.engine.root.routeAttachments.count == 1 }
        try #require(restored)
        await router.current.present(MacOSInlineRoute(number: 3, recorder: recorder))
        let third = await waitUntil { recorder.number == 3 }
        try #require(third)
        #expect(await router.current.resetToRoot())
        #expect(recorder.number == nil)
        #expect(router.engine.root.routeAttachments.count == 1)
    }

    @Test func globalFadeCoverPresentsAndDismissesAsSheetBeforeTheBranchMounts() async throws {
        let owner = RootRouter(), router = owner.engine
        let recorder = MacOSDismissRecorder()
        let host = WithRouter(routes: RootRouteMap {
            GlobalMap {
                testCover(RouteDestination(MacOSFadeRoute.self) { route, _ in route.destination() }, transition: .fade)
            }
            Branches { Branch("home") {} }
        }, router: owner) {
            Text("Starting up").frame(width: 320, height: 240)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.orderFront(nil)
        defer { window.close() }
        try #require(await waitUntil { router.root.lifecycle.isAvailable && router.root.presentationHostID != nil })
        let home = try #require(router.root.branchScopes["home"])
        #expect(router.currentRouteScope === home)
        #expect(home.presentationHostID == nil)
        await owner.current.present(MacOSFadeRoute(recorder: recorder))
        let cover = try #require(router.root.path.last)
        #expect(cover.presentationOrigin === router.root)
        #expect(await waitUntil { window.attachedSheet != nil && recorder.dismiss != nil })
        recorder.dismiss?()
        #expect(await waitUntil { window.attachedSheet == nil && router.root.path.isEmpty })
        #expect(router.currentRouteScope === home)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

private struct MacOSMapCompilationProbe: Hashable, Sendable {
    let hashCalls: OSAllocatedUnfairLock<Int>

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    func hash(into hasher: inout Hasher) {
        hashCalls.withLock { $0 += 1 }
        hasher.combine(0)
    }
}

@MainActor @Observable
private final class MacOSRouterRedrawControl {
    var revision = 0
    @ObservationIgnored var renderedRevision: Int?
    @ObservationIgnored var engine: RouterEngine?
}

private struct MacOSRedrawingRouterHost: View {
    let routes: RootRouteMap
    let control: MacOSRouterRedrawControl

    var body: some View {
        WithRouter(routes: routes) {
            MacOSRouterEngineReader(revision: control.revision, control: control)
        }
    }
}

private struct MacOSRouterEngineReader: View {
    let revision: Int
    let control: MacOSRouterRedrawControl
    @Environment(\.routerEngine) private var engine

    var body: some View {
        Text("Router revision \(revision)")
            .onChange(of: revision, initial: true) {
                control.engine = engine
                control.renderedRevision = revision
            }
    }
}

@MainActor @Observable
private final class MacOSHookCompositionControl {
    var duplicate = false
    var events: [String] = []
}

private struct MacOSHookCompositionRoot: View {
    let control: MacOSHookCompositionControl
    var body: some View {
        Text("Hook composition")
            .hooks {
                UnwindHandler(LoginRoute.self, expecting: String.self) { control.events.append("string:\($0)") }
            }
            .hooks {
                UnwindHandler(LoginRoute.self, expecting: Int.self) { control.events.append("int:\($0)") }
                if control.duplicate {
                    UnwindHandler(LoginRoute.self, expecting: String.self) { control.events.append("duplicate:\($0)") }
                }
            }
            .routing()
    }
}

@MainActor
private final class MacOSInlineRecorder { var number: Int? }

@MainActor
private final class MacOSScopeRecorder {
    var scope: RouteScope?
    var router: Router?
    var isVisible = false
}

private struct MacOSScopeReader: View {
    let recorder: MacOSScopeRecorder
    @Environment(\.routeScope) private var scope
    @Environment(\.router) private var router
    var body: some View {
        Text("Scope").frame(width: 320, height: 240)
            .onAppear { recorder.scope = scope; recorder.router = router; recorder.isVisible = true }
            .onDisappear { recorder.isVisible = false }
    }
}

private struct MacOSScopedReplacementRoute: Route {
    let recorder: MacOSScopeRecorder
    func destination() -> some View { MacOSScopeReader(recorder: recorder) }
}

@MainActor
@Observable
private final class MacOSInlineControl { var isEnabled = true }

@MainActor
@Observable
private final class MacOSLegacyPresentationControl { var showsSheet = false }

private struct MacOSLegacyPresentationHost: View {
    @Bindable var control: MacOSLegacyPresentationControl

    var body: some View {
        Text("Presenting content")
            .frame(width: 320, height: 240)
            .sheet(isPresented: $control.showsSheet) {
                VStack {
                    Text("Non-Departure sheet")
                        .routing()
                        .hooks {
                            ActionInterceptor(ContextProbeAction.self) { _ in }
                        }
                    Text("Non-Departure branch")
                        .routing("home")
                }
            }
            .routing()
    }
}

private struct MacOSPresentingRoute: Route {
    func destination() -> some View { Text("Presenting route") }
}

private struct MacOSPresentedOnlyRoute: Route {
    func destination() -> some View { Text("Presented-only route") }
}

private struct MacOSInlinePlaceholder: View {
    let control: MacOSInlineControl
    var body: some View {
        Text("Placeholder").frame(width: 320, height: 240)
            .id(control.isEnabled)
            .routing()
    }
}

private struct MacOSInlineRoute: Route {
    let number: Int
    let recorder: MacOSInlineRecorder
    @MainActor
    func destination() -> some View {
        Text("Selected \(number)").frame(width: 320, height: 240)
            .onAppear { recorder.number = number }
            .onDisappear { if recorder.number == number { recorder.number = nil } }
    }
}

@MainActor
private final class MacOSDismissRecorder {
    var dismiss: (() -> Void)?
}

private struct MacOSFadeRoute: Route {
    let recorder: MacOSDismissRecorder
    func destination() -> some View { MacOSFadeDestination(recorder: recorder) }
}

private struct MacOSFadeDestination: View {
    let recorder: MacOSDismissRecorder
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Text("Fade cover").frame(width: 240, height: 160)
            .onAppear { recorder.dismiss = { dismiss() } }
    }
}
#endif

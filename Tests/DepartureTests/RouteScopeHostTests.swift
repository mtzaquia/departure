import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite struct RouteScopeHostTests {
    @Test func nativeTeardownDoesNotRemoveDefinitions() {
        let engine = RouterEngine(routes: RootRouteMap { testPush(testDestination(HomeDetailRoute.self)) })
        engine.routeScopeDidInstallInView(engine.root)
        engine.routeScopeDidLeaveView(engine.root)
        #expect(engine.root.definitions.routeBinding(for: HomeDetailRoute.self) != nil)
        #expect(!engine.root.lifecycle.isInstalled)
    }
    @Test func hookSourcesComposeAndDetachIndependently() {
        let engine = RouterEngine()
        let scope = engine.root
        let action = HookDeclarationIdentity.actionInterceptor(ObjectIdentifier(ContextProbeAction.self))
        let unwind = HookDeclarationIdentity.unwindHandler(ObjectIdentifier(SettingsRoute.self))
        scope.installHookDeclarations(sourceID: "first", hookDeclarations: [ActionInterceptor(ContextProbeAction.self) { _ in }.declaration])
        scope.installHookDeclarations(sourceID: "second", hookDeclarations: [UnwindHandler(SettingsRoute.self) {}.declaration])
        #expect(scope.hookBinding(for: action, in: engine.tree) != nil)
        #expect(scope.hookBinding(for: unwind, in: engine.tree) != nil)
        scope.uninstallHookDeclarations(sourceID: "second")
        #expect(scope.hookBinding(for: action, in: engine.tree) != nil)
        #expect(scope.hookBinding(for: unwind, in: engine.tree) == nil)
        scope.uninstallHookDeclarations(sourceID: "first")
        #expect(scope.hookBinding(for: action, in: engine.tree) == nil)
    }
    @Test func branchScopeIdentitySurvivesNativeTeardown() throws {
        let engine = RouterEngine(routes: RootRouteMap { Branches { Branch("tab") { testPush(testDestination(HomeDetailRoute.self)) } } })
        let branch = try #require(engine.root.branchScopes["tab"])
        engine.routeScopeDidInstallInView(branch)
        engine.routeScopeDidLeaveView(branch)
        #expect(engine.root.branchScopes["tab"] === branch)
        #expect(branch.definitions.routeBinding(for: HomeDetailRoute.self) != nil)
    }
    @Test func staleManagedViewTeardownKeepsReplacement() {
        let scope = RouteScope(id: "root", route: nil)
        let first = UUID(), second = UUID()
        let view = PlatformView()
        scope.lifecycle.attach(view, id: first)
        scope.lifecycle.attach(view, id: second)
        scope.lifecycle.detach(id: first)
        #expect(scope.lifecycle.hostID == second)
        #expect(scope.lifecycle.isInstalled)
        // Live hooks retain the native ownership gate.
        #expect(scope.lifecycle.ownership(of: view) == .pending)
    }

    @Test func canonicalHostEventsCompleteReadinessWaitersOnce() async {
        let engine = RouterEngine()
        let scope = engine.root
        let first = UUID(), replacement = UUID()
        var installed = 0, uninstalled = 0
        let installation = Task { await scope.waitUntilInstalled(); installed += 1 }
        await Task.yield()
        engine.hostDidAttach(scope, view: nil, id: first)
        engine.hostDidAttach(scope, view: nil, id: first)
        await installation.value
        #expect(installed == 1)
        let uninstallation = Task { await scope.waitUntilUninstalled(); uninstalled += 1 }
        await Task.yield()
        engine.hostDidAttach(scope, view: nil, id: replacement)
        engine.hostDidDetach(scope, id: first)
        await Task.yield()
        #expect(uninstalled == 0)
        #expect(scope.lifecycle.isInstalled)
        engine.hostDidDetach(scope, id: replacement)
        engine.hostDidDetach(scope, id: replacement)
        await uninstallation.value
        #expect(uninstalled == 1)
        #expect(scope.lifecycle.hasEverInstalled)
    }
}

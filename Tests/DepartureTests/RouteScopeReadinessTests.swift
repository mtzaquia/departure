import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite struct RouteScopeReadinessTests {

    @Test func cancellingAnInstallationWaitCompletesWithoutAHostEvent() async {
        let engine = RouterEngine()
        var started = false
        let installation = Task {
            started = true
            return await engine.root.waitUntilInstalled(in: engine)
        }
        for _ in 0..<1000 where !started { await Task.yield() }
        installation.cancel()
        #expect(!(await installation.value))
        #expect(!engine.root.lifecycle.isInstalled)
        // A fresh wait still observes installation normally.
        let next = Task { await engine.root.waitUntilInstalled(in: engine) }
        engine.routeScopeDidInstallInView(engine.root)
        #expect(await next.value)
    }

    @Test func removedUninstalledDestinationReleasesItsActionRetry() async throws {
        let engine = RouterEngine(routes: RootRouteMap { testPush(destination(SettingsRoute.self)) })
        weak var retained: RetryLifetime?
        var retried = false
        func start() async {
            let lifetime = RetryLifetime()
            retained = lifetime
            await engine.performAction(UninstalledRerouteAction(lifetime: lifetime) { retried = true })
        }
        await start()
        for _ in 0..<1000 where engine.tree.rootPath.isEmpty { await Task.yield() }
        let destinationScope = try #require(engine.tree.rootPath.last)
        #expect(retained != nil)
        #expect(!destinationScope.lifecycle.isInstalled)
        #expect(await engine.resetToRoot())
        for _ in 0..<1000 where retained != nil { await Task.yield() }
        #expect(retained == nil)
        engine.routeScopeDidInstallInView(destinationScope)
        #expect(!retried)
    }

    @Test func physicalWaitsObserveBriefHostTransitions() async {
        let scope = RouteScope(id: "host", route: nil)
        let first = UUID(), replacement = UUID()
        var started = false
        let installation = Task {
            started = true
            return await scope.waitUntilInstalled()
        }
        for _ in 0..<1000 where !started { await Task.yield() }
        scope.lifecycle.attach(nil, id: first)
        scope.lifecycle.detach(id: first)
        #expect(await installation.value)
        #expect(!scope.lifecycle.isInstalled)

        scope.lifecycle.attach(nil, id: first)
        started = false
        let uninstallation = Task {
            started = true
            return await scope.waitUntilUninstalled()
        }
        for _ in 0..<1000 where !started { await Task.yield() }
        scope.lifecycle.detach(id: first)
        scope.lifecycle.attach(nil, id: replacement)
        #expect(await uninstallation.value)
        #expect(scope.lifecycle.isInstalled)
    }

    private func destination<R: Route>(_ type: R.Type) -> RouteDestination<R> {
        RouteDestination(type) { _, _ in EmptyView() }
    }
}

private final class RetryLifetime {}

private struct UninstalledRerouteAction: Action {
    let lifetime: RetryLifetime
    let didRetry: () -> Void

    func attemptAction(in context: ActionContext) async throws(ActionInvocationError) {
        guard context.isRunning(in: SettingsRoute.self) else { throw .reroute(SettingsRoute()) }
        didRetry()
    }
}

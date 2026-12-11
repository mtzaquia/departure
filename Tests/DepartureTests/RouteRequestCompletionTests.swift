import SwiftUI
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RouteRequestCompletionTests {
    @Test(arguments: [false, true])
    func nativeHostArrivalResumesAfterItsLifecycleCallback(detachBeforeResume: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("first") {}
                Branch("second") { testSheet(destination(SettingsRoute.self)) }
            }
        })
        engine.routeScopeDidInstallInView(engine.root)
        let branch = try #require(engine.root.branchScopes["second"])
        let origin = RouteRequestOrigin(scope: engine.root)
        let request = Task { await engine.requestRouteWhenReady(SettingsRoute(), origin: origin) }
        for _ in 0..<1000 where engine.pendingRoute?.operation == nil { await Task.yield() }
        let operation = try #require(engine.pendingRoute?.operation)
        #expect(engine.branchHostWaitWarning(for: operation)?.privateBranchValue == AnyHashable("second"))

        // didMoveToWindow/updateUIView are part of SwiftUI's current render pass.
        // Arrival must wake staging, without modifying the rendered path inline.
        let hostID = UUID()
        engine.hostDidAttach(branch, view: nil, id: hostID)
        engine.hostDidAttach(branch, view: nil, id: hostID)
        #expect(branch.path.isEmpty)
        #expect(engine.pendingRoute?.operation === operation)
        #expect(engine.branchHostWaitWarning(for: operation) == nil)

        if detachBeforeResume {
            engine.hostDidDetach(branch, id: hostID)
            for _ in 0..<20 { await Task.yield() }
            #expect(branch.path.isEmpty)
            #expect(engine.pendingRoute?.operation === operation)
            #expect(engine.branchHostWaitWarning(for: operation) != nil)
            engine.hostDidAttach(branch, view: nil, id: hostID)
        }

        #expect(await request.value === branch.path.last)
        #expect(branch.path.count == 1)
        #expect(engine.pendingRoute == nil)
        #expect(engine.branchHostWaitWarning(for: operation) == nil)
    }

    @Test(arguments: [false, true])
    func leavingTheTargetBranchCompletesItsPendingPresentation(switchAncestor: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("outer") {
                    Branches {
                        Branch("first") {}
                        Branch("second") { testPush(destination(SettingsRoute.self)) }
                    }
                }
                Branch("other") {}
            }
        })
        let outer = try #require(engine.root.branchScopes["outer"])
        let branch = try #require(outer.branchScopes["second"])
        engine.routeScopeDidInstallInView(outer)
        let router = Router(engine: engine, scope: outer).branch("second")
        let request = Task { await router.present(SettingsRoute()) }
        defer { request.cancel() }
        for _ in 0..<1000 where engine.pendingRoute?.operation == nil { await Task.yield() }
        let operation = try #require(engine.pendingRoute?.operation)
        #expect(outer.activeBranch == AnyHashable("second"))

        let selected = switchAncestor
            ? await engine.activateBranch("other", in: engine.root)
            : await engine.activateBranch("first", in: outer)
        #expect(selected)
        try #require(engine.pendingRoute == nil)
        await request.value
        #expect(engine.branchHostWaitWarning(for: operation) == nil)

        if switchAncestor { #expect(await engine.activateBranch("outer", in: engine.root)) }
        #expect(await engine.activateBranch("second", in: outer))
        engine.routeScopeDidInstallInView(branch)
        engine.resumePendingRoute(for: "second", in: outer)
        #expect(branch.path.isEmpty)
    }

    @Test func removingTheBranchContainerCompletesItsPendingPresentation() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(destination(HomeDetailRoute.self)) {
                Branches {
                    Branch("first") {}
                    Branch("second") { testPush(destination(SettingsRoute.self)) }
                }
            }
        })
        await engine.present(HomeDetailRoute())
        let container = try #require(engine.tree.rootPath.last)
        let branch = try #require(container.branchScopes["second"])
        engine.routeScopeDidInstallInView(container)
        defer { engine.routeScopeDidLeaveView(container) }
        let router = Router(engine: engine, scope: container)
        let request = Task { await router.branch("second").present(SettingsRoute()) }
        defer { request.cancel() }
        for _ in 0..<1000 where engine.pendingRoute?.operation == nil { await Task.yield() }
        let operation = try #require(engine.pendingRoute?.operation)

        let unwind = Task { await router.unwind(.current) }
        for _ in 0..<1000 where container.belongs(to: engine.tree) { await Task.yield() }
        try #require(!container.belongs(to: engine.tree))
        try #require(engine.pendingRoute == nil)
        await request.value
        #expect(engine.branchHostWaitWarning(for: operation) == nil)

        engine.routeScopeDidLeaveView(container)
        #expect(await unwind.value)
        #expect(branch.path.isEmpty)
    }

    @Test(arguments: [false, true])
    func branchPresentationReturnsItsExactDestinationAfterReveal(concurrent: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: concurrent) {
                Branch("first") {}
                Branch("second") { testSheet(destination(SettingsRoute.self)) }
            }
        })
        let branch = try #require(engine.root.branchScopes["second"])
        let result = await engine.requestRouteWhenReady(SettingsRoute(), origin: RouteRequestOrigin(scope: engine.root))
        // A resumed native host and the scheduled mounted-host refresh must not insert twice.
        engine.routeScopeDidInstallInView(branch)
        engine.resumePendingRoute(for: "second", in: engine.root)
        #expect(result === branch.path.last)
        #expect(branch.path.count == 1)
        #expect(engine.pendingRoute == nil)
        #expect(!engine.isNavigating)
    }

    @Test func equivalentRouteReturnsTheReusedScopeAfterTeardown() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(destination(HomeDetailRoute.self)) { testSheet(destination(SettingsRoute.self)) }
        })
        await engine.present(HomeDetailRoute())
        let reused = try #require(engine.tree.rootPath.last)
        await engine.present(SettingsRoute())
        let outgoing = try #require(engine.tree.rootPath.last)
        engine.routeScopeDidInstallInView(outgoing)
        let request = Task { await engine.requestRouteWhenReady(HomeDetailRoute()) }
        for _ in 0..<1000 where !engine.isNavigating { await Task.yield() }
        #expect(engine.tree.rootPath.last === reused)
        engine.routeScopeDidLeaveView(outgoing)
        #expect(await request.value === reused)
        #expect(!engine.isNavigating)
    }

    @Test(arguments: [false, true])
    func nestedInvalidSelectionDoesNotPartiallyRevealItsAncestors(duplicateOwners: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("first") {}
                Branch("second") {
                    Branches {
                        Branch("inner-first") {}
                        Branch("inner-second") { testPush(destination(SettingsRoute.self)) }
                    }
                }
            }
        })
        let inner = try #require(engine.root.branchScopes["second"])
        if duplicateOwners {
            for _ in 0..<2 {
                inner.bindRoutingHost(RoutePresentationHostID(), automatic: false,
                    selection: AnyRouteBranchSelection(Binding.constant("inner-first")))
            }
        } else {
            inner.bindRoutingHost(RoutePresentationHostID(), automatic: false,
                selection: AnyRouteBranchSelection(Binding.constant(0)))
        }
        await Router(engine: engine, scope: engine.root).branch("second").branch("inner-second").present(SettingsRoute())
        #expect(engine.root.activeBranch == AnyHashable("first"))
        #expect(inner.activeBranch == AnyHashable("inner-first"))
        #expect(inner.branchScopes.values.allSatisfy { $0.path.isEmpty })
        #expect(engine.pendingRoute == nil)
    }

    @Test func invalidEnclosingSelectionDoesNotRevealAnOuterTabForADeeperDestination() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("first") {}
                Branch("second") {
                    Branches {
                        Branch("inner-first") {}
                        Branch("inner-second") {
                            testPush(destination(RootRoute.self)) { testPush(destination(SettingsRoute.self)) }
                        }
                    }
                }
            }
        })
        await Router(engine: engine, scope: engine.root).branch("second").branch("inner-second").present(RootRoute())
        let inner = try #require(engine.root.branchScopes["second"])
        let branch = try #require(inner.branchScopes["inner-second"])
        // The prior implementation returned before deferred insertion. Complete
        // that same native staging step before comparing selection behavior.
        engine.routeScopeDidInstallInView(branch)
        let source = try #require(branch.path.last)
        #expect(await engine.activateBranch("first", in: engine.root))
        for _ in 0..<2 {
            inner.bindRoutingHost(RoutePresentationHostID(), automatic: false,
                selection: AnyRouteBranchSelection(Binding.constant("inner-second")))
        }
        await Router(engine: engine, scope: source).present(SettingsRoute())
        #expect(engine.root.activeBranch == AnyHashable("first"))
        #expect(inner.branchScopes["inner-second"]?.path.last === source)
        #expect(engine.pendingRoute == nil)
    }

    @Test func actionRerouteFromABranchRetriesAtItsCommonAncestorDestination() async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            testSheet(destination(SettingsRoute.self))
            Branches(concurrent: true) {
                Branch("first") { testPush(destination(HomeDetailRoute.self)) }
                Branch("second") {}
            }
        }, router: owner) { EmptyView() }
        await owner.current.present(HomeDetailRoute())
        let branch = try #require(owner.engine.root.branchScopes["first"])
        let source = try #require(branch.path.last)
        owner.engine.routeScopeDidInstallInView(source)
        var events: [String] = []
        let action = AncestorRerouteAction { events.append($0) }
        await Router(engine: owner.engine, scope: source).perform(action)
        for _ in 0..<1000 where owner.engine.tree.rootPath.isEmpty { await Task.yield() }
        let target = try #require(owner.engine.tree.rootPath.last)
        target.installHookDeclarations(hookDeclarations: [
            ActionInterceptor(AncestorRerouteAction.self) { invocation in
                events.append("destination interceptor")
                try? await invocation()
            }.declaration,
        ])
        #expect(events == ["reroute"])
        owner.engine.routeScopeDidInstallInView(target)
        for _ in 0..<1000 where events.count < 3 { await Task.yield() }
        #expect(events == ["reroute", "destination interceptor", "ran"])
    }

    @Test func supersededBufferedRequestReturnsNilAndLatestReturnsItsDestination() async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            testSheet(destination(SettingsRoute.self))
            testSheet(destination(LoginRoute.self))
            testSheet(destination(HomeDetailRoute.self))
        }, router: owner) { EmptyView() }
        let origin = RouteRequestOrigin(scope: owner.engine.root)
        await owner.current.present(SettingsRoute())
        let outgoing = try #require(owner.engine.tree.rootPath.last)
        owner.engine.routeScopeDidInstallInView(outgoing)
        let unwind = Task { await owner.current.resetToRoot() }
        for _ in 0..<1000 where !owner.engine.isNavigating { await Task.yield() }
        let first = Task { await owner.engine.requestRouteWhenReady(LoginRoute(), origin: origin) }
        for _ in 0..<1000 where owner.engine.pendingRoute == nil { await Task.yield() }
        let latest = Task { await owner.engine.requestRouteWhenReady(HomeDetailRoute(), origin: origin) }
        for _ in 0..<1000 where !(owner.engine.pendingRoute?.route is HomeDetailRoute) { await Task.yield() }
        #expect(await first.value == nil)
        owner.engine.routeScopeDidLeaveView(outgoing)
        #expect(await unwind.value)
        #expect(await latest.value === owner.engine.tree.rootPath.last)
        #expect(owner.engine.tree.rootPath.last?.route is HomeDetailRoute)
        #expect(owner.engine.pendingRoute == nil)
    }

    private func destination<R: Route>(_ type: R.Type) -> RouteDestination<R> {
        RouteDestination(type) { _, _ in EmptyView() }
    }
}

@MainActor
private struct AncestorRerouteAction: Action {
    let record: (String) -> Void
    func attemptAction(in context: ActionContext) async throws(ActionInvocationError) {
        guard context.isRunning(in: SettingsRoute.self) else {
            record("reroute")
            throw .reroute(SettingsRoute())
        }
        record("ran")
    }
}

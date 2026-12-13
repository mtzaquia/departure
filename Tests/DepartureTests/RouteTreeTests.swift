import SwiftUI
import Observation
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RouteTreeTests {
    @Test func aCutKeepsBranchesAtItsAnchorAndDropsRedundantDescendantCuts() async throws {
        let (engine, path, container) = try await nestedBranchFixture(rootIsBranched: false)
        let active = try #require(container.branchScopes["active"])
        let pushed = try #require(active.path.last)
        let next = RouteScope(id: "next", route: LoginRoute())
        path.append(next)

        let plan = RouteTree.UnwindPlan(retaining: [next, pushed, active, container, active])
        #expect(plan.retainedScopes.map(ObjectIdentifier.init) == [active, container].map(ObjectIdentifier.init))
        #expect(plan.removedScopes.map(ObjectIdentifier.init) == [pushed, next].map(ObjectIdentifier.init))
        engine.applyUnwindPlan(plan)
        #expect(container.belongs(to: engine.tree))
        #expect(active.belongs(to: engine.tree))
        #expect(active.path.isEmpty)
        #expect(container.branchScopes["inactive"]?.path.last?.route is MessageRoute)
        #expect(!pushed.belongs(to: engine.tree))
        #expect(!next.belongs(to: engine.tree))
    }

    @Test func scopeAnchorsCaptureAnOutgoingSubtreeWithoutRedundantBranchCuts() async throws {
        let (engine, _, container) = try await nestedBranchFixture(rootIsBranched: false)
        let active = try #require(container.branchScopes["active"])
        let inactive = try #require(container.branchScopes["inactive"])
        let activePush = try #require(active.path.last)
        let inactivePush = try #require(inactive.path.last)
        let plan = RouteTree.UnwindPlan(retaining: [active, engine.root, inactive])
        #expect(plan.retainedScopes.count == 1)
        #expect(plan.retainedScopes.first === engine.root)
        #expect(plan.removedScopes.count == 3)
        engine.applyUnwindPlan(plan)
        #expect(engine.tree.rootPath.isEmpty)
        #expect(plan.removedScopes.contains { $0 === container })
        #expect(plan.preservedPaths.first { $0.routePath === active.path }?.scopes.first === activePush)
        #expect(plan.preservedPaths.first { $0.routePath === inactive.path }?.scopes.first === inactivePush)
        #expect(active.path.last === activePush)
        #expect(inactive.path.last === inactivePush)
        #expect(!activePush.belongs(to: engine.tree))
        #expect(!inactivePush.belongs(to: engine.tree))
    }

    @Test(arguments: [false, true])
    func rootUnwindRetainsOnlyBranchesWhoseContainerSurvives(rootIsBranched: Bool) async throws {
        let (engine, _, container) = try await nestedBranchFixture(rootIsBranched: rootIsBranched)
        let active = try #require(container.branchScopes["active"])
        let inactive = try #require(container.branchScopes["inactive"])
        let activePush = try #require(active.path.last)
        let inactivePush = try #require(inactive.path.last)
        let captured = Router(engine: engine, scope: inactivePush)
        let plan = engine.tree.rootUnwindPlan()
        #expect(plan.removedScopes.contains { $0 === activePush })
        #expect(plan.removedScopes.contains { $0 === inactivePush })
        #expect(plan.preservedPaths.contains { $0.routePath === inactive.path })
        #expect(!plan.retainedScopes.contains { $0 === active || $0 === inactive })
        #expect(await Router(engine: engine, scope: container).resetToRoot())
        #expect(!container.belongs(to: engine.tree))
        #expect(!activePush.belongs(to: engine.tree))
        #expect(!inactivePush.belongs(to: engine.tree))
        #expect(active.path.last === activePush)
        #expect(inactive.path.last === inactivePush)
        #expect(engine.tree.routePath(containing: active) == nil)
        #expect(engine.tree.routePath(containing: inactive) == nil)

        if rootIsBranched {
            let other = try #require(engine.root.branchScopes["other"])
            #expect(other.path.last?.route is TransactionRoute)
            #expect(other.belongs(to: engine.tree))
            #expect(engine.root.branchScopes["main"]?.path.isEmpty == true)
        } else {
            #expect(engine.tree.rootPath.isEmpty)
        }

        let inactivePathBefore = inactive.path.scopes.map(ObjectIdentifier.init)
        await captured.present(MessageRoute())
        #expect(inactive.path.scopes.map(ObjectIdentifier.init) == inactivePathBefore)
    }

    @Test func detachingAContainerRemovesItsBranchesFromLiveTopologyWithoutClearingThem() async throws {
        let (engine, outerPath, container) = try await nestedBranchFixture(rootIsBranched: false)
        let active = try #require(container.branchScopes["active"])
        let inactive = try #require(container.branchScopes["inactive"])

        // Detach the owning edge; retained outgoing objects need not be emptied.
        outerPath.keepThrough(try #require(outerPath.owner))

        #expect(active.path.last?.route is HomeDetailRoute)
        #expect(inactive.path.last?.route is MessageRoute)
        #expect(!active.belongs(to: engine.tree))
        #expect(!inactive.belongs(to: engine.tree))
        #expect(engine.tree.routePath(containing: active) == nil)
        #expect(engine.tree.routePath(containing: inactive) == nil)
        await Router(engine: engine, scope: engine.root).present(LoginRoute())
        let replacement = try #require(outerPath.last)
        #expect(replacement !== container)
        #expect(replacement.branchScopes["active"]?.path.isEmpty == true)
        #expect(replacement.branchScopes["inactive"]?.path.isEmpty == true)
    }

    @Test func detachedBranchesAreReleasedByARCWhenOutgoingOwnersAreReleased() async throws {
        let (engine, probe) = try await detachBranchSubtree()
        #expect(probe.isReleased)
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test func activePositionObservesCanonicalBranchStateWithoutEngineReconciliation() throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch(AppTab.home) {}
                Branch(AppTab.wallet) {}
            }
        })
        let home = try #require(engine.root.branchScopes[AppTab.home])
        let wallet = try #require(engine.root.branchScopes[AppTab.wallet])
        let (selection, _) = tabSelection(.home)
        let binding = AnyRouteBranchSelection(selection)
        engine.bindTestBranchSelection(binding, in: engine.root)
        let changes = ObservationCount()
        withObservationTracking {
            #expect(engine.activeRouteScopeID == ObjectIdentifier(home))
            #expect(engine.tree.currentRouteScope === home)
            #expect(engine.tree.currentRoutePath === home.path)
        } onChange: {
            MainActor.assumeIsolated { changes.value += 1 }
        }
        // A native refresh with the same selection must not invalidate its own projection.
        engine.bindTestBranchSelection(binding, in: engine.root)
        #expect(changes.value == 0)
        #expect(engine.root.setActiveBranch(AppTab.wallet))
        #expect(changes.value == 1)
        #expect(engine.activeRouteScopeID == ObjectIdentifier(wallet))
        #expect(engine.tree.currentRouteScope === wallet)
        #expect(engine.tree.currentRoutePath === wallet.path)
        #expect(engine.routePhase(for: wallet) == .active)
        #expect(engine.routePhase(for: home) == .active)
    }

    @Test func nestedModalsStayOnTheirOriginalPath() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(NumberedRoute.self)) {
                testSheet(testDestination(LoginRoute.self)) {
                    testPush(testDestination(HomeDetailRoute.self)) {
                        testCover(testDestination(AlertRoute.self))
                    }
                    Branches {
                        Branch("inner") { testPush(testDestination(MessageRoute.self)) }
                    }
                }
            }
        })
        await engine.present(NumberedRoute(number: 1))
        await engine.present(LoginRoute())
        await engine.present(HomeDetailRoute())
        await engine.present(AlertRoute())
        let path = engine.tree.rootPath
        let scopes = path.scopes
        #expect(scopes.count == 4)
        #expect(scopes.compactMap(\.previousRouteScope).map(ObjectIdentifier.init)
            == ([engine.root] + scopes.dropLast()).map(ObjectIdentifier.init))
        let push = try #require(scopes.first)
        let sheet = try #require(scopes.first { $0.route is LoginRoute })
        let detail = try #require(scopes.first { $0.route is HomeDetailRoute })
        let cover = try #require(scopes.first { $0.route is AlertRoute })
        let inner = try #require(sheet.branchScopes["inner"])
        #expect(engine.tree.currentRouteScope === cover)
        #expect(engine.tree.currentRoutePath === path)
        #expect(scopes.map { ObjectIdentifier($0.modalRoot) }
            == [engine.root, sheet, sheet, cover].map(ObjectIdentifier.init))
        #expect(engine.root.continuation === push)
        #expect(engine.root.modal === sheet)
        #expect(sheet.continuation === detail)
        #expect(sheet.modal === cover)
        #expect(inner.modalRoot === sheet.modalRoot)
        #expect(inner.parent === sheet && inner.previousRouteScope == nil)
        #expect(scopes.allSatisfy { $0.path === path && $0.belongs(to: engine.tree) })
        let stale = Router(engine: engine, scope: detail)
        #expect(await Router(engine: engine, scope: sheet).unwind(.current))
        #expect(path.scopes.count == 1)
        #expect(path.last === push)
        #expect(engine.tree.currentRouteScope === push)
        #expect(engine.tree.currentRoutePath === path)
        #expect(engine.root.modal == nil)
        #expect(sheet.modal == nil)
        #expect(sheet.continuation === detail)
        #expect(!inner.belongs(to: engine.tree))
        #expect(!detail.belongs(to: engine.tree))
        await stale.present(AlertRoute())
        #expect(path.last === push)
    }

    @Test func branchesShareModalCapacityWhileKeepingIndependentForwardPaths() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch("home") {
                    testPush(testDestination(NumberedRoute.self)) {
                        testSheet(testDestination(LoginRoute.self)) {
                            testPush(testDestination(HomeDetailRoute.self)) {
                                testSheet(testDestination(AlertRoute.self))
                            }
                        }
                    }
                }
                Branch("wallet") {
                    testPush(testDestination(TransactionRoute.self)) {
                        testSheet(testDestination(MessageRoute.self))
                    }
                }
            }
        })
        let home = try #require(engine.root.branchScopes["home"])
        let wallet = try #require(engine.root.branchScopes["wallet"])
        engine.hostDidAttach(home, view: nil, id: UUID())
        engine.hostDidAttach(wallet, view: nil, id: UUID())
        let router = Router(engine: engine, scope: engine.root)
        await router.branch("home").present(NumberedRoute(number: 1))
        await router.branch("wallet").present(TransactionRoute())
        let homePush = try #require(home.path.last)
        let walletPush = try #require(wallet.path.last)
        await Router(engine: engine, scope: homePush).present(LoginRoute())
        let sheet = try #require(home.path.last)
        await Router(engine: engine, scope: sheet).present(HomeDetailRoute())
        let detail = try #require(home.path.last)
        await Router(engine: engine, scope: detail).present(AlertRoute())
        let nested = try #require(home.path.last)
        #expect(home.modalRoot === wallet.modalRoot)
        #expect(home.modalRoot === engine.root.modalRoot)
        #expect(home.modal === sheet)
        #expect(sheet.modal === nested)
        await Router(engine: engine, scope: walletPush).present(MessageRoute())
        let replacement = try #require(wallet.path.last)
        #expect(replacement.route is MessageRoute)
        #expect(engine.root.modal === replacement)
        #expect(home.path.scopes.count == 1)
        #expect(home.path.last === homePush)
        #expect(wallet.path.scopes.count == 2)
        #expect(wallet.path.first === walletPush)
        #expect(sheet.modal == nil)
        #expect(!sheet.belongs(to: engine.tree))
        #expect(!nested.belongs(to: engine.tree))
        #expect(await Router(engine: engine, scope: walletPush).unwind(.current))
        #expect(wallet.path.isEmpty)
        #expect(home.path.last === homePush)
        #expect(engine.root.modal == nil)
    }


}

@MainActor
private func nestedBranchFixture(rootIsBranched: Bool) async throws -> (RouterEngine, RoutePath, RouteScope) {
    let feature = RouteMap {
        testPush(testDestination(LoginRoute.self)) {
            Branches {
                Branch("active") { testPush(testDestination(HomeDetailRoute.self)) }
                Branch("inactive") { testPush(testDestination(MessageRoute.self)) }
            }
        }
    }
    let engine = RouterEngine(routes: RootRouteMap {
        if rootIsBranched {
            Branches {
                Branch("main") { feature }
                Branch("other") { testPush(testDestination(TransactionRoute.self)) }
            }
        } else {
            feature
        }
    })
    let root = Router(engine: engine, scope: engine.root)
    func present(_ route: any Route, using router: Router) async {
        await router.present(route)
        // Mounted exclusive branch hosts observe selection before the append resumes.
        for _ in 0..<20 where engine.pendingRoute != nil { await Task.yield() }
        #expect(engine.pendingRoute == nil)
    }
    let source: Router
    let outerPath: RoutePath
    if rootIsBranched {
        for branch in engine.root.branchScopes.values { engine.hostDidAttach(branch, view: nil, id: UUID()) }
        await present(TransactionRoute(), using: root.branch("other"))
        source = root.branch("main")
        outerPath = try #require(engine.root.branchScopes["main"]?.path)
    } else {
        source = root
        outerPath = engine.tree.rootPath
    }
    await present(LoginRoute(), using: source)
    let container = try #require(outerPath.last)
    for branch in container.branchScopes.values { engine.hostDidAttach(branch, view: nil, id: UUID()) }
    let router = Router(engine: engine, scope: container)
    await present(MessageRoute(), using: router.branch("inactive"))
    await present(HomeDetailRoute(), using: router.branch("active"))
    _ = try #require(container.branchScopes["active"]?.path.last)
    _ = try #require(container.branchScopes["inactive"]?.path.last)
    return (engine, outerPath, container)
}

@MainActor private final class ObservationCount { var value = 0 }

@MainActor
private final class BranchLifetimeProbe {
    weak var container: RouteScope?
    weak var active: RouteScope?
    weak var inactive: RouteScope?
    weak var activePush: RouteScope?
    weak var inactivePush: RouteScope?

    init(container: RouteScope) {
        self.container = container
        active = container.branchScopes["active"]
        inactive = container.branchScopes["inactive"]
        activePush = active?.path.last
        inactivePush = inactive?.path.last
    }

    var isReleased: Bool {
        container == nil && active == nil && inactive == nil && activePush == nil && inactivePush == nil
    }
}

@MainActor
private func detachBranchSubtree() async throws -> (RouterEngine, BranchLifetimeProbe) {
    let (engine, path, container) = try await nestedBranchFixture(rootIsBranched: false)
    let probe = BranchLifetimeProbe(container: container)
    path.keepThrough(try #require(path.owner))
    return (engine, probe)
}

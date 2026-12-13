import Observation
import SwiftUI
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RouteOwnershipTests {
    @Test func modalObservationIgnoresUnrelatedPushesButTracksSharedPresentation() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch("list") { testPush(testDestination(HomeDetailRoute.self)) }
                Branch("detail") { testSheet(testDestination(MessageRoute.self)) }
            }
        })
        let list = try #require(engine.root.branchScopes["list"])
        let detail = try #require(engine.root.branchScopes["detail"])
        let changes = OwnershipObservationCount()
        withObservationTracking {
            #expect(detail.modal == nil)
        } onChange: {
            MainActor.assumeIsolated { changes.value += 1 }
        }

        await Router(engine: engine, scope: list).present(HomeDetailRoute())
        #expect(list.path.last?.route is HomeDetailRoute)
        #expect(changes.value == 0)
        await Router(engine: engine, scope: detail).present(MessageRoute())
        #expect(changes.value == 1)
        #expect(list.modal?.route is MessageRoute)
        #expect(list.modal === detail.modal)
    }

    @Test func detachingABranchedModalReleasesItsEntireSubtree() async throws {
        let (engine, probe) = try await detachModalSubtree()
        #expect(probe.scope == nil)
        #expect(engine.root.modal == nil)
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test func outgoingSnapshotRetainsObjectsWithoutBlockingANewModal() async throws {
        let engine: RouterEngine
        let probe: RoutingOwnershipProbe
        var snapshot: PresentedRoute?
        (engine, snapshot, probe) = try await snapshotDetachedModalSubtree()
        #expect(probe.scope != nil)
        #expect(snapshot!.scope.belongs(to: engine.tree) == false)
        #expect(!engine.tree.rootPath.contains(snapshot!.scope))
        #expect(engine.root.modal == nil)

        let root = Router(engine: engine, scope: engine.root)
        await root.present(LoginRoute())
        let replacement = try #require(engine.tree.rootPath.last)
        let branch = try #require(replacement.branchScopes["modal"])
        engine.hostDidAttach(branch, view: nil, id: UUID())
        await Router(engine: engine, scope: replacement).branch("modal").present(MessageRoute())
        let modal = try #require(branch.path.last)
        #expect(engine.root.modal === modal)
        #expect(modal !== probe.scope)

        // The outgoing destination remains intact for its native exit.
        #expect(snapshot!.scope.branchScopes["modal"]?.path.last === probe.scope)
        snapshot = nil
        #expect(probe.scope == nil)
    }

    @Test func modalObservationInvalidatesWhenItsPresenterIsRemoved() async throws {
        let (engine, container, modal) = try await modalSubtree()
        let changes = OwnershipObservationCount()
        withObservationTracking {
            #expect(engine.root.modal === modal)
        } onChange: {
            MainActor.assumeIsolated { changes.value += 1 }
        }
        engine.tree.rootPath.keepThrough(engine.root)
        #expect(changes.value == 1)
        #expect(engine.root.modal == nil)
        #expect(container.branchScopes["modal"]?.path.last === modal)
    }

    @Test func storedRoutingEnvironmentDoesNotRetainItsScopeOrEngine() async {
        let (probe, source, scoped, action) = storedRoutingEnvironment()
        #expect(probe.engine == nil)
        #expect(probe.scope == nil)
        #expect(source.routeScope == nil)
        #expect(source.router.engine == nil)
        #expect(source.locale.identifier == "nl_NL")
        #expect(await action() == false)
        await scoped.present(LoginRoute())
        #expect(await scoped.resetToRoot() == false)
    }

    @Test func explicitlyCreatedRouterOwnsItsContainer() {
        var router: RootRouter? = RootRouter()
        let probe = RoutingOwnershipProbe(engine: router!.engine, scope: router!.engine.root)
        #expect(probe.engine != nil)
        #expect(probe.scope != nil)
        router = nil
        #expect(probe.engine == nil)
        #expect(probe.scope == nil)
    }
}

@MainActor
private func modalSubtree() async throws -> (RouterEngine, RouteScope, RouteScope) {
    let engine = RouterEngine(routes: RootRouteMap {
        testPush(testDestination(LoginRoute.self)) {
            Branches {
                Branch("modal") { testSheet(testDestination(MessageRoute.self)) }
            }
        }
    })
    let root = Router(engine: engine, scope: engine.root)
    await root.present(LoginRoute())
    let container = try #require(engine.tree.rootPath.last)
    let branch = try #require(container.branchScopes["modal"])
    engine.hostDidAttach(branch, view: nil, id: UUID())
    await Router(engine: engine, scope: container).branch("modal").present(MessageRoute())
    let modal = try #require(branch.path.last)
    return (engine, container, modal)
}

@MainActor
private func detachModalSubtree() async throws -> (RouterEngine, RoutingOwnershipProbe) {
    let (engine, _, modal) = try await modalSubtree()
    let probe = RoutingOwnershipProbe(engine: engine, scope: modal)
    engine.tree.rootPath.keepThrough(engine.root)
    return (engine, probe)
}

@MainActor
private func snapshotDetachedModalSubtree() async throws -> (RouterEngine, PresentedRoute, RoutingOwnershipProbe) {
    let (engine, container, modal) = try await modalSubtree()
    let probe = RoutingOwnershipProbe(engine: engine, scope: modal)
    let snapshot = PresentedRoute(scope: container)
    engine.tree.rootPath.keepThrough(engine.root)
    return (engine, snapshot, probe)
}

@MainActor
private func storedRoutingEnvironment() -> (RoutingOwnershipProbe, EnvironmentValues, Router, UnwindRouteAction) {
    let engine = RouterEngine()
    let scope = engine.root
    let scoped = Router(engine: engine, scope: scope)
    let action = UnwindRouteAction(router: engine, routeScope: scope)
    var environment = EnvironmentValues()
    environment.routerEngine = engine
    environment.routeScope = scope
    environment.router = scoped
    environment.locale = Locale(identifier: "nl_NL")
    return (RoutingOwnershipProbe(engine: engine, scope: scope), environment, scoped, action)
}

@MainActor private final class OwnershipObservationCount { var value = 0 }

@MainActor
private final class RoutingOwnershipProbe {
    weak var engine: RouterEngine?
    weak var scope: RouteScope?

    init(engine: RouterEngine, scope: RouteScope) {
        self.engine = engine
        self.scope = scope
    }
}

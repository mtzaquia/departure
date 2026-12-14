import SwiftUI
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NavigationOperationTests {
    @Test func aSimplePushDoesNotStartTeardown() async {
        let engine = RouterEngine(routes: RootRouteMap { testPush(destination(SettingsRoute.self)) })
        withObservationTracking {
            #expect(!engine.isNavigating)
        } onChange: {
            Issue.record("An insertion with no outgoing views started a removal.")
        }
        await engine.present(SettingsRoute())
        #expect(engine.currentRouteScope.route is SettingsRoute)
    }

    @Test func removalCommitsOnlyOnce() {
        let operation = RouterEngine.NavigationOperation(plan: .init())
        #expect(operation.commit() != nil)
        #expect(operation.commit(updatedUnwindPlan: .init()) == nil)
        operation.finishTeardown()
        #expect(operation.commit() == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func presentationWaitsForTeardownAndInsertion(teardownFirst: Bool, discard: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("first") {}
                Branch("second") {
                    testPush(destination(HomeDetailRoute.self))
                    testPush(destination(SettingsRoute.self))
                }
            }
        })
        let branch = try #require(engine.root.branchScopes["second"])
        await engine.present(HomeDetailRoute())
        let outgoing = try #require(branch.path.last)
        if teardownFirst { #expect(await engine.activateBranch("first", in: engine.root)) }
        engine.routeScopeDidInstallInView(engine.root)
        engine.routeScopeDidInstallInView(outgoing)
        defer { engine.routeScopeDidLeaveView(outgoing) }
        var returned = false
        let caller = Task {
            defer { returned = true }
            return await engine.requestRouteWhenReady(SettingsRoute(), origin: RouteRequestOrigin(scope: engine.root))
        }
        defer { caller.cancel() }
        for _ in 0..<1000 where engine.pendingPresentation == nil { await Task.yield() }
        let pending = try #require(engine.pendingPresentation)
        if teardownFirst {
            engine.routeScopeDidLeaveView(outgoing)
            for _ in 0..<1000 where !pending.isWaitingForHost { await Task.yield() }
            try #require(pending.isWaitingForHost)
            #expect(!engine.isNavigating)
            #expect(!returned)
        }
        engine.routeScopeDidInstallInView(branch)
        if discard { try #require(engine.acceptedPresentationRequest).cancelPendingPresentation() }
        else { engine.resumePendingPresentation(pending) }
        if !teardownFirst {
            await Task.yield()
            #expect(engine.isNavigating)
            #expect(!returned)
            engine.routeScopeDidLeaveView(outgoing)
        }

        let result = await caller.value
        #expect(returned)
        #expect(!engine.isNavigating)
        #expect(engine.pendingPresentation == nil)
        engine.resumePendingPresentation(pending)
        #expect(branch.path.count == (discard ? 0 : 1))
        #expect(result === branch.path.last)
    }

    @Test(arguments: [false, true])
    func branchContinuationKeepsItsCallerUntilInsertionOrSupersession(insert: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches { Branch("host") { testPush(destination(SettingsRoute.self)) } }
        })
        let branch = try #require(engine.root.branchScopes["host"])
        let match = try #require(engine.tree.resolvePresentation(of: SettingsRoute())?.declaration)
        let presentation = RouterEngine.PendingPresentation(route: SettingsRoute(), match: match)
        engine.acceptTestPresentation(presentation)
        var started = false, completed = false
        let caller = Task {
            started = true
            let destination = await presentation.result()
            completed = true
            return destination
        }
        for _ in 0..<1000 where !started { await Task.yield() }
        #expect(!completed)
        if insert { engine.routeScopeDidInstallInView(branch) }
        else { try #require(engine.acceptedPresentationRequest).cancelPendingPresentation() }
        let presentedScope = await caller.value
        #expect(completed)
        #expect(presentedScope === (insert ? branch.path.last : nil))
        #expect(branch.path.count == (insert ? 1 : 0))
        engine.resumePendingPresentation(presentation)
        #expect(branch.path.count == (insert ? 1 : 0))
        #expect(engine.pendingRoute == nil)
    }

    @Test func staleCancellationAndRefreshCannotConsumeANewerRequestForTheSameBranch() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches { Branch("tab") { testPush(destination(SettingsRoute.self)) } }
        })
        let branch = try #require(engine.root.branchScopes["tab"])
        let match = try #require(engine.tree.resolvePresentation(of: SettingsRoute())?.declaration)
        let first = RouterEngine.PendingPresentation(route: SettingsRoute(), match: match)
        let next = RouterEngine.PendingPresentation(route: SettingsRoute(), match: match)
        engine.acceptTestPresentation(first)
        let previousOwner = try #require(engine.acceptedPresentationRequest)
        engine.acceptTestPresentation(next)
        #expect(previousOwner.pendingPresentation == nil)
        previousOwner.cancelPendingPresentation()
        engine.resumePendingPresentation(first)
        #expect(branch.path.isEmpty)
        #expect(engine.pendingPresentation === next)
        #expect(await first.result() == nil)

        engine.resumePendingPresentation(next)
        #expect(await next.result() === branch.path.last)
        #expect(branch.path.count == 1)
    }

    @Test func cancelledReplacementCompletesTeardownWithoutPresentingItsContinuation() async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            testSheet(destination(SettingsRoute.self))
            testSheet(destination(LoginRoute.self))
        }, router: owner) { EmptyView() }
        await owner.current.present(SettingsRoute())
        let old = try #require(owner.engine.tree.rootPath.last)
        owner.engine.routeScopeDidInstallInView(old)
        let oldUnwind = UnwindRouteAction(router: owner.engine, routeScope: old)
        let root = Router(engine: owner.engine, scope: owner.engine.root)
        let request = Task { await root.present(LoginRoute()) }
        for _ in 0..<1000 where !owner.engine.tree.rootPath.isEmpty { await Task.yield() }
        #expect(owner.engine.isNavigating)
        request.cancel()
        owner.engine.routeScopeDidLeaveView(old)
        await request.value
        #expect(owner.engine.tree.rootPath.isEmpty)
        #expect(!owner.engine.isNavigating)
        #expect(owner.engine.pendingRoute == nil)
        #expect(!(await oldUnwind()))
        await root.present(LoginRoute())
        #expect(owner.engine.tree.rootPath.last?.route is LoginRoute)
    }

    private func destination<R: Route>(_ type: R.Type) -> RouteDestination<R> {
        RouteDestination(type) { _, _ in EmptyView() }
    }
}

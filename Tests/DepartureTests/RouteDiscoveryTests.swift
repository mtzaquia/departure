import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite(.timeLimit(.minutes(1)))
struct RouteDiscoveryTests {
    private struct Editor: Route {}
    private struct Profile: Route, Equatable { let number: Int }
    private let profile = Profile(number: 42)

    @Test(arguments: [false, true])
    func rootCannotBorrowChildrenFromAGlobal(mounted: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches { Branch("home") {} }
            GlobalMap { Cover(Editor.self) { Push(Profile.self) } }
        } destinations: {
            RouteDestination(Editor.self) { _, _ in EmptyView() }
            RouteDestination(Profile.self) { _, _ in EmptyView() }
        })
        let root = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["home"])
        if mounted {
            for scope in [engine.root, home] {
                engine.hostDidAttach(scope, view: nil, id: UUID())
                scope.bindRoutingHost(RoutePresentationHostID(), automatic: true)
            }
        }
        await root.present(Editor())
        let editor = engine.currentRouteScope
        try #require(editor.route is Editor)
        await root.present(profile)
        #expect(engine.currentRouteScope === editor)
        await root.branch("home").present(profile)
        #expect(engine.currentRouteScope === editor)
        await Router(engine: engine, scope: editor).present(profile)
        #expect(engine.currentRouteScope.presentationOrigin === editor)
    }

    @Test(arguments: [false, true])
    func selectedHistoryIsPrivateToItsBranchAndContainer(concurrent: Bool) async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches(concurrent: concurrent) {
                Branch("list") {}
                Branch("detail") { Push(Editor.self) { Push(Profile.self) } }
            }
        } destinations: {
            RouteDestination(Editor.self) { _, _ in EmptyView() }
            RouteDestination(Profile.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        let list = owner.current
        await list.present(Editor())
        let editor = owner.engine.currentRouteScope
        try #require(editor.route is Editor)
        await list.present(profile)
        #expect(owner.engine.currentRouteScope === editor)
        await owner.root.present(profile)
        #expect(owner.engine.currentRouteScope.presentationOrigin === editor)
        await owner.current.unwind(.current)
        await list.branch("detail").present(profile)
        #expect(owner.engine.currentRouteScope.presentationOrigin === editor)
    }

    @Test(arguments: [false, true], [false, true])
    func ambiguousBranchesRequireAnAddress(reverse: Bool, concurrent: Bool) async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches(concurrent: concurrent) {
                Branch("home") { Push(Editor.self) }
                Branch(reverse ? "b" : "a") { Push(Profile.self) }
                Branch(reverse ? "a" : "b") { Push(Profile.self) }
            }
        } destinations: {
            RouteDestination(Editor.self) { _, _ in EmptyView() }
            RouteDestination(Profile.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.current.present(Editor())
        let editor = owner.current
        await editor.present(profile)
        #expect(owner.current == editor)
        #expect(owner.engine.root.activeBranch == AnyHashable("home"))
        await owner.root.branch("b").present(profile)
        let selected = owner.current
        #expect(owner.engine.root.activeBranch == AnyHashable("b"))
        #expect(owner.engine.currentRouteScope.route as? Profile == profile)
        await owner.root.present(profile)
        #expect(owner.current == selected)
    }

    @Test(arguments: [false, true])
    func capturedRouterRevealsItsOwnEqualVisitWhenCovered(global: Bool) async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            if global {
                GlobalMap { Cover(Profile.self) { Push(Editor.self) } }
            } else {
                Push(Profile.self) { Push(Editor.self) }
            }
        } destinations: {
            RouteDestination(Editor.self) { _, _ in EmptyView() }
            RouteDestination(Profile.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.present(profile)
        let captured = owner.current
        await captured.present(Editor())
        let child = owner.engine.currentRouteScope
        try #require(child.route is Editor)

        await captured.present(profile)
        #expect(owner.current == captured)
        #expect(!child.belongs(to: owner.engine.tree))
        await captured.present(profile)
        #expect(owner.current == captured)
    }

    @Test(arguments: [false, true])
    func equalValueFromAnotherDeclarationCannotSatisfyARootPush(nestedSheet: Bool) async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Push(Profile.self)
            Push(Editor.self) {
                if nestedSheet { Sheet(Profile.self) } else { Push(Profile.self) }
            }
        } destinations: {
            RouteDestination(Editor.self) { _, _ in EmptyView() }
            RouteDestination(Profile.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.present(Editor())
        await owner.current.present(profile)
        let nested = owner.engine.currentRouteScope
        try #require(nested.route as? Profile == profile)
        await owner.root.present(profile)
        let rootProfile = owner.engine.currentRouteScope
        #expect(!nested.belongs(to: owner.engine.tree))
        #expect(rootProfile.presentationOrigin === owner.engine.root)
        #expect(rootProfile.presentationDeclaration?.presentationKind == .push)
        await owner.root.present(profile)
        #expect(owner.engine.currentRouteScope === rootProfile)
    }
}

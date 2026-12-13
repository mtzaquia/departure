import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite(.timeLimit(.minutes(1))) struct PresentationUnwindHookTests {
    enum Style: CaseIterable, Sendable { case push, replace, sheet, cover }

    private struct A: Route {}
    private struct B: Route {}
    private struct C: Route {}
    private struct D: Route {}
    private struct Missing: Route {}

    @Test(arguments: Style.allCases, [false, true])
    func presentingDFromCAutomaticallyCrawlsBackToB(style: Style, cancel: Bool) async throws {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Push(A.self) {
                Push(B.self) {
                    switch style {
                    case .push: Push(C.self)
                    case .replace: Replace(C.self)
                    case .sheet: Sheet(C.self)
                    case .cover: Cover(C.self)
                    }
                    Push(D.self)
                }
            }
        } destinations: {
            destination(A.self)
            destination(B.self)
            destination(C.self)
            destination(D.self)
        }, router: owner) { EmptyView() }
        let engine = owner.engine
        let events = Events()
        await owner.current.present(A())
        let a = engine.currentRouteScope
        await owner.current.present(B())
        let b = engine.currentRouteScope
        b.installHookDeclarations(hookDeclarations: [
            UnwindHandler(C.self) { events.values.append("C") }.declaration
        ])
        await owner.current.present(C())
        let c = engine.currentRouteScope
        try #require(c.route is C)
        let fromC = owner.current
        await fromC.present(Missing())
        #expect(engine.currentRouteScope === c)

        engine.routeScopeDidInstallInView(c)
        let presentation = Task { await fromC.present(D()) }
        await waitUntil { !c.belongs(to: engine.tree) }
        #expect(engine.currentRouteScope === b)
        #expect(engine.isNavigating)
        if cancel { presentation.cancel() }
        engine.routeScopeDidLeaveView(c)
        await presentation.value

        #expect(engine.root.continuation === a)
        #expect(a.continuation === b)
        #expect(events.values.isEmpty)
        #expect(!engine.isNavigating)
        if cancel {
            #expect(b.continuation == nil)
        } else {
            let d = try #require(b.continuation)
            #expect(d.route is D)
            #expect(d.presentationOrigin === b)
            #expect(engine.currentRouteScope === d)
        }
    }

    @Test(arguments: Style.allCases)
    func equalityReuseSkipsHandlersAndStillWaitsForOutgoingTeardown(style: Style) async throws {
        let owner = localFixture(style)
        let engine = owner.engine
        let events = Events()
        await owner.current.present(Parent(value: 1))
        let retained = try #require(engine.tree.rootPath.last)
        retained.installHookDeclarations(hookDeclarations: [
            UnwindHandler(Child.self) { events.values.append("child") }.declaration,
        ])
        await owner.current.present(Child())
        let outgoing = try #require(engine.tree.rootPath.last)
        engine.routeScopeDidInstallInView(outgoing)
        let request = Task { await owner.current.present(Parent(value: 1)) }
        await waitUntil { engine.tree.rootPath.count == 1 }
        #expect(engine.tree.rootPath.last === retained)
        #expect(events.values.isEmpty)
        #expect(engine.isNavigating)
        // Outgoing native write-back cannot turn presentation cleanup into notification.
        engine.routePresentationBinding(from: retained, matching: .push).wrappedValue = nil
        #expect(events.values.isEmpty)
        engine.routeScopeDidLeaveView(outgoing)
        await request.value
        #expect(!engine.isNavigating)
        #expect(!engine.hasOutgoingPresentations)
        #expect(events.values.isEmpty)

        await owner.current.present(Child())
        #expect(await owner.current.unwind(.current))
        #expect(events.values == ["child"])
    }

    @Test(arguments: Style.allCases)
    func ancestorCrawlbackSkipsHandlersWhenPresentingADifferentValue(style: Style) async throws {
        let owner = localFixture(style)
        let engine = owner.engine
        let events = Events()
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(Parent.self) { events.values.append("parent") }.declaration,
            UnwindHandler(Child.self) { events.values.append("child") }.declaration,
        ])
        await owner.current.present(Parent(value: 1))
        let old = try #require(engine.tree.rootPath.last)
        await owner.current.present(Child())
        await owner.current.present(Parent(value: 2))
        #expect(engine.tree.rootPath.count == 1)
        #expect(engine.tree.rootPath.last !== old)
        #expect((engine.tree.rootPath.last?.route as? Parent)?.value == 2)
        #expect(events.values.isEmpty)
        #expect(await owner.current.unwind(.current))
        #expect(events.values == ["parent"])
    }

    private func localFixture(_ style: Style) -> RootRouter {
        let owner = RootRouter()
        let children = RouteMap { testPush(destination(Child.self)) }
        _ = WithRouter(routes: RootRouteMap {
            switch style {
            case .push: testPush(destination(Parent.self)) { children }
            case .replace: testReplace(destination(Parent.self)) { children }
            case .sheet: testSheet(destination(Parent.self)) { children }
            case .cover: testCover(destination(Parent.self)) { children }
            }
        }, router: owner) { EmptyView() }
        return owner
    }

    private func destination<R: Route>(_ type: R.Type) -> RouteDestination<R> {
        RouteDestination(type) { _, _ in EmptyView() }
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition())
    }
}

@MainActor private final class Events { var values: [String] = [] }
private struct Parent: Route, Equatable { let value: Int }
private struct Child: Route {}

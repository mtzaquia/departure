import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite(.timeLimit(.minutes(1)))
struct UnwindExecutionTests {
    enum Removal: CaseIterable, Sendable { case unwind, reset, native, sibling }

    @Test(arguments: Removal.allCases)
    func removingTheSameSheetRespectsTheInitiatingCommand(_ removal: Removal) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SettingsRoute.self))
            testPush(testDestination(HomeDetailRoute.self))
            GlobalMap { testCover(testDestination(LoginRoute.self)) }
        })
        let owner = RootRouter(engine: engine)
        var calls = 0
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(SettingsRoute.self) { calls += 1 }.declaration
        ])
        await owner.current.present(SettingsRoute())
        let sheet = engine.currentRouteScope
        let captured = owner.current
        engine.routeScopeDidInstallInView(sheet)
        await captured.present(LoginRoute())
        let global = engine.currentRouteScope
        try #require(global.route is LoginRoute)

        let request = Task {
            switch removal {
            case .unwind: #expect(await captured.unwind(.current))
            case .reset: #expect(await captured.resetToRoot())
            case .native: engine.nativePresentationDidDismiss(sheet)
            case .sibling: await captured.present(HomeDetailRoute())
            }
        }
        await waitUntil { !sheet.belongs(to: engine.tree) }
        #expect(engine.isNavigating)
        #expect(calls == (removal == .sibling ? 0 : 1))
        #expect(global.belongs(to: engine.tree) == (removal == .native))
        #expect(engine.currentRouteScope === (removal == .native ? global : engine.root))
        engine.routeScopeDidLeaveView(sheet)
        await request.value
        await waitUntil { !engine.isNavigating }
        #expect(sheet.unwindHandlerDeliveries.isEmpty)
        #expect(!engine.hasOutgoingPresentations)
        switch removal {
        case .unwind, .reset: #expect(engine.currentRouteScope === engine.root)
        case .native: #expect(engine.currentRouteScope === global)
        case .sibling: #expect(engine.currentRouteScope.route is HomeDetailRoute)
        }
    }

    @Test func aNativeCallbackCannotDismissARehostedVisitAfterHandlerEntry() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            GlobalMap { testCover(testDestination(LoginRoute.self)) }
        })
        await engine.present(LoginRoute())
        let visit = try #require(engine.tree.rootPath.last)
        var calls = 0
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(LoginRoute.self) {
                calls += 1
                if calls == 1 { visit.endNativePresentationForRehosting() }
            }.declaration
        ])
        engine.nativePresentationDidDismiss(visit)
        await waitUntil { !engine.isNavigating }
        #expect(calls == 1)
        #expect(visit.unwindHandlerDeliveries.isEmpty)
        #expect(engine.currentRouteScope === visit)

        engine.nativePresentationDidDismiss(visit)
        await waitUntil { !engine.isNavigating }
        #expect(calls == 2)
        #expect(engine.currentRouteScope === engine.root)
    }

    @Test func nativeWritebackWithoutAHandlerCommitsBeforeReturning() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SettingsRoute.self))
        })
        await engine.present(SettingsRoute())
        let departing = try #require(engine.tree.rootPath.last)
        engine.routeScopeDidInstallInView(departing)

        engine.routePresentationBinding(from: engine.root, matching: .sheet).wrappedValue = nil
        #expect(engine.tree.rootPath.isEmpty)
        #expect(engine.isNavigating)
        engine.routeScopeDidLeaveView(departing)
        await waitUntil { !engine.isNavigating }
        #expect(!engine.hasOutgoingPresentations)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition())
    }
}

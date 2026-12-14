import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite struct BranchSelectionTests {
    @Test(arguments: [false, true])
    func duplicateOwnersDisableSelectionUntilOneRemains(removeFirst: Bool) async throws {
        let engine = fixture()
        let first = Selection("first"), second = Selection("second")
        let firstOwner = RouteScopeAttachment.ID(), secondOwner = RouteScopeAttachment.ID()
        bind(first, owner: firstOwner, in: engine)
        bind(second, owner: secondOwner, in: engine)
        #expect(engine.root.hasConflictingBranchSelection)
        #expect(first.value == "first")
        #expect(second.value == "first")

        let router = Router(engine: engine, scope: engine.root)
        await router.branch("second").present(Second())
        #expect(engine.root.activeBranch == AnyHashable("first"))
        #expect(engine.root.branchScopes.values.allSatisfy { $0.path.isEmpty })
        #expect(engine.pendingRoute == nil)

        // A native write cannot choose a winner while configuration is ambiguous.
        second.value = "second"
        engine.synchronizeBranchSelection(ownedBy: secondOwner, in: engine.root)
        #expect(second.value == "first")
        engine.root.setRoutingHost(nil, for: removeFirst ? firstOwner : secondOwner)
        #expect(!engine.root.hasConflictingBranchSelection)
        await router.branch("second").present(Second())
        #expect(engine.root.branchScopes["second"]?.path.last?.route is Second)
        #expect((removeFirst ? second : first).value == "second")
        #expect((removeFirst ? first : second).value == "first")
    }

    @Test func refreshingOneOwnerReplacesItsCallbackWithoutCreatingAConflict() async {
        let engine = fixture()
        let owner = RouteScopeAttachment.ID()
        let original = Selection("second"), refreshed = Selection("second")
        bind(original, owner: owner, in: engine)
        bind(refreshed, owner: owner, in: engine)
        #expect(!engine.root.hasConflictingBranchSelection)
        await Router(engine: engine, scope: engine.root).branch("first").present(First())
        #expect(refreshed.value == "first")
        #expect(original.value == "second")
    }

    @Test func plainRoutingHostsDoNotCompeteForSelectionOwnership() async {
        let engine = fixture()
        let selection = Selection("first")
        bind(selection, owner: RouteScopeAttachment.ID(), in: engine)
        engine.root.setRoutingHost(.automatic, for: RouteScopeAttachment.ID())
        engine.root.setRoutingHost(.explicit, for: RouteScopeAttachment.ID())
        #expect(!engine.root.hasConflictingBranchSelection)
        await Router(engine: engine, scope: engine.root).branch("second").present(Second())
        #expect(selection.value == "second")
    }

    @Test func detachingSelectionOwnerRetainsModelSelectionAndReleasesItsCallback() async {
        let engine = fixture()
        let selection = Selection("first")
        let owner = RouteScopeAttachment.ID()
        bind(selection, owner: owner, in: engine)
        engine.root.setRoutingHost(nil, for: owner)
        await Router(engine: engine, scope: engine.root).branch("second").present(Second())
        #expect(engine.root.activeBranch == AnyHashable("second"))
        #expect(selection.value == "first")
        #expect(engine.root.branchSelection == nil)
    }

    @Test func mismatchedBindingRejectsActivationWithoutChangingThePath() async {
        let engine = fixture()
        var selection = 0
        let owner = RouteScopeAttachment.ID()
        engine.root.setRoutingHost(.branch(AnyRouteBranchSelection(Binding(get: { selection }, set: { selection = $0 }))), for: owner)
        engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        await Router(engine: engine, scope: engine.root).branch("second").present(Second())
        #expect(selection == 0)
        #expect(engine.root.activeBranch == AnyHashable(0))
        #expect(engine.root.branchScopes.values.allSatisfy { $0.path.isEmpty })
        #expect(engine.pendingRoute == nil)
    }

    @Test func optionalSelectionCanRepresentNonoptionalBranchValues() {
        var selection: String? = "first"
        let erased = AnyRouteBranchSelection(Binding(get: { selection }, set: { selection = $0 }))
        #expect(erased.setValue("second"))
        #expect(selection == "second")
    }

    @Test func outgoingSelectionOwnersCannotWriteBindingsAfterTheirScopeLeavesTheTree() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(LoginRoute.self)) {
                Branches { Branch("first") {}; Branch("second") {} }
            }
        })
        await engine.present(LoginRoute())
        let outgoing = try #require(engine.tree.rootPath.last)
        let selection = Selection("first"), duplicate = Selection("first")
        let owner = RouteScopeAttachment.ID()
        bind(selection, owner: owner, in: engine, scope: outgoing)
        bind(duplicate, owner: RouteScopeAttachment.ID(), in: engine, scope: outgoing)
        #expect(await engine.resetToRoot())
        selection.value = "second"
        duplicate.value = "second"
        engine.synchronizeBranchSelection(ownedBy: owner, in: outgoing)
        engine.synchronizeBranchSelection(ownedBy: owner, in: outgoing, restoring: true)
        #expect(selection.value == "second")
        #expect(duplicate.value == "second")
        #expect(outgoing.activeBranch == AnyHashable("first"))
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test(arguments: [false, true], BranchSwitch.allCases)
    func switchingExclusiveBranchesRemovesModalAndRetainsPresenter(fromDetail: Bool, method: BranchSwitch) async throws {
        let engine = modalFixture()
        let router = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["first"])
        let wallet = try #require(engine.root.branchScopes["second"])
        let owner = RouteScopeAttachment.ID()
        let selection = Selection("first")
        bind(selection, owner: owner, in: engine)

        let presenter: RouteScope
        let style: RoutePresentationKind
        if fromDetail {
            await router.branch("first").present(First())
            presenter = try #require(home.path.last)
            style = .cover(.slide)
        } else {
            presenter = home
            style = .sheet
        }
        let presentingRouter = Router(engine: engine, scope: presenter)
        await presentingRouter.present(LoginRoute())
        let modal = try #require(engine.routePresentation(from: presenter, matching: style)?.scope)
        await Router(engine: engine, scope: modal).present(HomeDetailRoute())
        let modalChild = try #require(home.path.last)

        switch method {
        case .discovered: await router.present(Second())
        case .targeted: await router.branch("second").present(Second())
        case .binding:
            selection.value = "second"
            engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        }

        #expect(selection.value == "second")
        #expect(engine.currentRouteScope === (wallet.path.last ?? wallet))
        #expect(engine.root.modal == nil)
        #expect(!modal.belongs(to: engine.tree))
        #expect(!modalChild.belongs(to: engine.tree))
        #expect(home.activeLocalScope === presenter)
        #expect(engine.routePresentation(from: presenter, matching: style) == nil)

        selection.value = "first"
        engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        #expect(engine.currentRouteScope === presenter)
        #expect(engine.routePhase(for: presenter) == .active)
        await presentingRouter.present(LoginRoute())
        let reopened = try #require(engine.routePresentation(from: presenter, matching: style)?.scope)
        #expect(reopened !== modal)
    }

    @Test(arguments: [false, true], BranchSwitch.allCases)
    func switchingExclusiveBranchesKeepsGlobalCoverActive(fromDetail: Bool, method: BranchSwitch) async throws {
        let engine = modalFixture()
        let router = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["first"])
        let wallet = try #require(engine.root.branchScopes["second"])
        let owner = RouteScopeAttachment.ID()
        let selection = Selection("first")
        bind(selection, owner: owner, in: engine)
        if fromDetail { await router.branch("first").present(First()) }
        let presenter = home.activeLocalScope
        var received: String?
        presenter.installHookDeclarations(sourceID: "global-result", hookDeclarations: [
            UnwindHandler(BranchGlobalCover.self, expecting: String.self) { received = $0 }.declaration
        ])

        await router.present(BranchGlobalCover())
        let cover = engine.currentRouteScope
        try #require(cover.route is BranchGlobalCover)
        #expect(cover.presentationOrigin === presenter)
        let captured = Router(engine: engine, scope: cover)
        let binding = engine.routePresentationBinding(from: engine.root, matching: .cover(.slide), hostedBy: owner)
        #expect(binding.wrappedValue?.scope === cover)

        switch method {
        case .discovered: await router.present(Second())
        case .targeted: await router.branch("second").present(Second())
        case .binding:
            selection.value = "second"
            engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        }

        #expect(selection.value == "second")
        if method != .binding { #expect(wallet.path.last?.route is Second) }
        #expect(cover.belongs(to: engine.tree))
        #expect(engine.currentRouteScope === cover)
        #expect(engine.routePhase(for: cover) == .active)
        #expect(binding.wrappedValue?.scope === cover)

        await router.present(BranchGlobalCover())
        #expect(engine.currentRouteScope === cover)
        #expect(cover.continuation == nil)
        #expect(await captured.unwind(.current, payload: "unlocked"))
        #expect(received == "unlocked")
        #expect(engine.currentRouteScope === wallet.activeLocalScope)
        #expect(home.activeLocalScope === presenter)
    }

    @Test(arguments: [false, true], [false, true])
    func nativePopAndExclusiveBranchSwitchKeepTheGlobal(switchFirst: Bool, stagesNativePop: Bool) async throws {
        let engine = modalFixture()
        if stagesNativePop { engine.ios17NavigationStackPushWorkaround = IOS17NavigationStackPushWorkaround() }
        let router = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["first"])
        let wallet = try #require(engine.root.branchScopes["second"])
        let owner = RouteScopeAttachment.ID()
        let selection = Selection("first")
        bind(selection, owner: owner, in: engine)
        await router.present(First())
        let detail = engine.currentRouteScope
        engine.routeScopeDidInstallInView(detail)
        let pop = engine.routePresentationBinding(from: home, matching: .push)
        var result: String?
        home.installHookDeclarations(hookDeclarations: [
            UnwindHandler(BranchGlobalCover.self, expecting: String.self) { result = $0 }.declaration
        ])
        await router.present(BranchGlobalCover())
        let global = engine.currentRouteScope
        let close = engine.unwindRouteAction(from: global)

        if !switchFirst { pop.wrappedValue = nil }
        selection.value = "second"
        engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        if switchFirst { pop.wrappedValue = nil }
        engine.routeScopeDidLeaveView(detail)
        for _ in 0..<1000 where detail.belongs(to: engine.tree) || engine.isNavigating { await Task.yield() }

        #expect(!detail.belongs(to: engine.tree))
        #expect(global.previousRouteScope === home)
        #expect(engine.currentRouteScope === global)
        #expect(engine.routePhase(for: global) == .active)
        await router.present(BranchGlobalCover())
        #expect(engine.currentRouteScope === global)
        #expect(await close(payload: "unlocked"))
        #expect(result == "unlocked")
        #expect(engine.currentRouteScope === wallet)
    }

    @Test func containerHostedSheetFollowsItsBranchEvenBeforeCleanup() async throws {
        let engine = modalFixture()
        let selection = Selection("first")
        let owner = RouteScopeAttachment.ID()
        bind(selection, owner: owner, in: engine)
        engine.routeScopeDidInstallInView(engine.root)
        let router = Router(engine: engine, scope: engine.root)
        await router.branch("first").present(LoginRoute())
        let sheet = try #require(engine.root.modal)
        let binding = engine.routePresentationBinding(from: engine.root, matching: .sheet, hostedBy: owner)
        #expect(binding.wrappedValue?.scope === sheet)

        // Read the binding between the selection write and the path change.
        engine.root.setActiveBranch("second")
        #expect(sheet.belongs(to: engine.tree))
        #expect(binding.wrappedValue == nil)
    }

    @Test func successorModalWaitsForBranchDismissalToFinish() async throws {
        let engine = modalFixture()
        let router = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["first"])
        let wallet = try #require(engine.root.branchScopes["second"])
        let owner = RouteScopeAttachment.ID()
        let selection = Selection("first")
        bind(selection, owner: owner, in: engine)
        await router.branch("first").present(LoginRoute())
        let outgoing = try #require(engine.routePresentation(from: home, matching: .sheet))
        let lifetime = NativePresentationLifetime()
        lifetime.synchronize(outgoing)
        lifetime.didAdmitPresentation(of: outgoing.id)

        selection.value = "second"
        engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        #expect(engine.root.modal == nil)
        #expect(engine.isNavigating)

        let successor = Task { await router.branch("second").present(TransactionRoute()) }
        for _ in 0..<1000 where engine.waitingRequest == nil { await Task.yield() }
        #expect(engine.waitingRequest?.route is TransactionRoute)
        #expect(wallet.path.isEmpty)

        lifetime.synchronize(engine.routePresentation(from: home, matching: .sheet))
        lifetime.completeDismissal(of: outgoing.id, in: engine)
        await successor.value
        let presented = try #require(engine.routePresentation(from: wallet, matching: .sheet)?.scope)
        #expect(presented.route is TransactionRoute)
        #expect(engine.currentRouteScope === presented)
        #expect(!engine.isNavigating)
    }

    @Test(arguments: [BranchSwitch.discovered, .targeted])
    func switchingToPresentAModalWaitsForTheGlobalCover(method: BranchSwitch) async throws {
        let engine = modalFixture()
        let router = Router(engine: engine, scope: engine.root)
        let wallet = try #require(engine.root.branchScopes["second"])
        await router.present(BranchGlobalCover())
        let cover = engine.currentRouteScope
        let requester = method == .targeted ? router.branch("second") : router
        let request = Task { await requester.present(TransactionRoute()) }
        defer { request.cancel() }
        for _ in 0..<1000 where engine.root.activeBranch != AnyHashable("second") { await Task.yield() }

        #expect(engine.root.activeBranch == AnyHashable("second"))
        #expect(engine.currentRouteScope === cover)
        #expect(wallet.path.isEmpty)
        try #require(cover.belongs(to: engine.tree))
        #expect(await engine.unwindRouteAction(from: cover)())
        await request.value
        #expect(engine.currentRouteScope.route is TransactionRoute)
        #expect(engine.currentRouteScope === wallet.path.last)
    }

    @Test(arguments: [false, true])
    func selectionRetainsAModalWhenItsPresenterStillParticipates(concurrent: Bool) async throws {
        let engine = modalFixture(concurrent: concurrent)
        let router = Router(engine: engine, scope: engine.root)
        let owner = RouteScopeAttachment.ID()
        let selection = Selection("first")
        bind(selection, owner: owner, in: engine)
        if concurrent { await router.branch("first").present(LoginRoute()) }
        else { await router.present(SettingsRoute()) }
        let modal = try #require(engine.root.modal)

        selection.value = "second"
        engine.synchronizeBranchSelection(ownedBy: owner, in: engine.root)
        #expect(engine.root.activeBranch == AnyHashable("second"))
        #expect(engine.root.modal === modal)
        #expect(engine.currentRouteScope === modal)
    }

    enum BranchSwitch: CaseIterable, Sendable {
        case discovered, targeted, binding
    }

    private func modalFixture(concurrent: Bool = false) -> RouterEngine {
        let modal = testDestination(LoginRoute.self)
        let modalChild = testDestination(HomeDetailRoute.self)
        return RouterEngine(routes: RootRouteMap {
            GlobalMap { testCover(testDestination(BranchGlobalCover.self)) }
            testSheet(testDestination(SettingsRoute.self))
            Branches(concurrent: concurrent) {
                Branch("first") {
                    testSheet(modal) { testPush(modalChild) }
                    testPush(testDestination(First.self)) {
                        testCover(modal) { testPush(modalChild) }
                    }
                }
                Branch("second") {
                    testPush(testDestination(Second.self))
                    testSheet(testDestination(TransactionRoute.self))
                }
            }
        })
    }

    private func fixture() -> RouterEngine {
        RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch("first") { testPush(testDestination(First.self)) }
                Branch("second") { testPush(testDestination(Second.self)) }
            }
        })
    }

    private func bind(_ selection: Selection, owner: RouteScopeAttachment.ID, in engine: RouterEngine, scope: RouteScope? = nil) {
        let scope = scope ?? engine.root
        scope.setRoutingHost(.branch(AnyRouteBranchSelection(Binding(get: { selection.value }, set: { selection.value = $0 }))), for: owner)
        engine.synchronizeBranchSelection(ownedBy: owner, in: scope)
    }
}

@MainActor private final class Selection {
    var value: String
    init(_ value: String) { self.value = value }
}
private struct First: Route, Equatable {}
private struct Second: Route, Equatable {}
private struct BranchGlobalCover: Route, Equatable {}

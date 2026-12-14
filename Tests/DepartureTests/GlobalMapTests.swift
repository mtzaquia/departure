import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite(.timeLimit(.minutes(1)))
struct GlobalMapTests {
    private func fixture(transition: Cover.Transition = .fade) -> RootRouter {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Push(Outside.self)
            Sheet(AppModal.self) { Push(AppDetail.self) }
            GlobalMap {
                Cover(Lock.self, transition: transition) {
                    Sheet(Help.self)
                    Push(Child.self)
                }
                Sheet(SecondFactor.self)
                Cover(SecondLock.self)
            }
        } destinations: {
            RouteDestination(Outside.self) { _, _ in Text("Outside") }
            RouteDestination(AppModal.self) { _, _ in Text("App modal") }
            RouteDestination(AppDetail.self) { _, _ in Text("App detail") }
            RouteDestination(Lock.self) { _, _ in Text("Lock") }
            RouteDestination(Help.self) { _, _ in Text("Help") }
            RouteDestination(Child.self) { _, _ in Text("Child") }
            RouteDestination(SecondFactor.self) { _, _ in Text("2FA") }
            RouteDestination(SecondLock.self) { _, _ in Text("Second lock") }
        }, router: owner) { EmptyView() }
        return owner
    }

    @Test func oneMapProvidesSeveralGlobalRoutesWithoutLocalAttachments() async {
        let owner = fixture()
        #expect(owner.engine.root.routeAttachments.count == 2)
        #expect(owner.engine.root.definitions.globals?.routeAttachments.count == 3)
        await owner.root.present(SecondFactor())
        #expect(owner.engine.currentRouteScope.route is SecondFactor)
        #expect(owner.engine.currentRouteScope.routePresentation?.isGlobalRoute == true)
    }

    @Test(arguments: Cover.Transition.allCases)
    func globalCoverStacksOverAnExistingModalAndPush(transition: Cover.Transition) async throws {
        let owner = fixture(transition: transition), engine = owner.engine
        await owner.current.present(AppModal())
        await owner.current.present(AppDetail())
        let detail = engine.currentRouteScope
        await owner.root.present(Lock())
        let lock = engine.currentRouteScope
        #expect(lock.route is Lock)
        #expect(lock.presentationOrigin === detail)
        #expect(lock.modalRoot !== detail.modalRoot)
        #expect(detail.belongs(to: engine.tree))
        #expect(engine.routePhase(for: lock) == .active)
        #expect(engine.routePhase(for: detail) == .inactive)
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === detail)
    }

    @Test func coveredRootCanPresentLocalRoutesWithoutBuffering() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.root.present(Outside())
        #expect(engine.currentRouteScope.route is Outside)
        #expect(!lock.belongs(to: engine.tree))
        #expect(engine.pendingPresentation == nil)
        #expect(engine.waitingRequest == nil)
        #expect(!engine.isNavigating)
    }

    @Test func coveredSourceCanPresentGlobalOverTheForeground() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.root.present(SecondFactor())
        #expect(engine.currentRouteScope.route is SecondFactor)
        #expect(engine.currentRouteScope.presentationOrigin === lock)
        #expect(lock.belongs(to: engine.tree))
    }

    @Test(arguments: [false, true])
    func localLookupUsesTheRequestingScope(coveredSource: Bool) async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        let requester = coveredSource ? owner.root : owner.current
        await requester.present(Help())
        if coveredSource {
            #expect(engine.currentRouteScope === lock)
        } else {
            #expect(engine.currentRouteScope.route is Help)
            #expect(engine.currentRouteScope.presentationOrigin === lock)
            #expect(engine.currentRouteScope.routePresentation?.isGlobalRoute == false)
        }
    }

    @Test func globalOverlayAllowsCrawlbackToTheApp() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(SecondFactor())
        await owner.current.present(Outside())
        #expect(engine.currentRouteScope.route is Outside)
        #expect(!lock.belongs(to: engine.tree))
    }

    @Test func localChildAllowsCrawlbackToTheApp() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(Help())
        #expect(engine.routePhase(for: lock) == .inactive)
        await owner.current.present(Outside())
        #expect(engine.currentRouteScope.route is Outside)
        #expect(!lock.belongs(to: engine.tree))
    }

    @Test func pushedChildCanResetTheTree() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(Child())
        #expect(engine.currentRouteScope.route is Child)
        #expect(engine.routePhase(for: lock) == .inactive)
        #expect(await owner.current.resetToRoot())
        #expect(engine.root.path.isEmpty)
    }

    @Test(arguments: [false, true])
    func returningToAGlobalDoesNotRestrictSubsequentNavigation(global: Bool) async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        if global { await owner.current.present(SecondFactor()) }
        else { await owner.current.present(Child()) }
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === lock)
        #expect(engine.routePhase(for: lock) == .active)
        await owner.root.present(Outside())
        #expect(engine.currentRouteScope.route is Outside)
        #expect(!lock.belongs(to: engine.tree))
    }

    @Test func anotherGlobalCanCoverAnExistingGlobal() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let first = engine.currentRouteScope
        await owner.root.present(SecondLock())
        let second = engine.currentRouteScope
        #expect(second.route is SecondLock)
        #expect(second.presentationOrigin === first)
        #expect(first.belongs(to: engine.tree))
        #expect(engine.routePhase(for: first) == .inactive)
        #expect(engine.routePhase(for: second) == .active)
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === first)
    }

    @Test func capturedDismissalKeepsExactInstanceIdentity() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        let dismiss = engine.unwindRouteAction(from: lock)
        #expect(await dismiss())
        #expect(engine.root.path.isEmpty)
        await owner.root.present(Lock())
        let replacement = engine.currentRouteScope
        #expect(!((await dismiss())))
        #expect(engine.currentRouteScope === replacement)
    }

    @Test(arguments: [false, true])
    func coveredSourceCanResetOrUnwindItsAncestor(reset: Bool) async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(AppModal())
        let lower = owner.current
        await owner.current.present(Lock())
        if reset { #expect(await lower.resetToRoot()) }
        else { #expect(await lower.unwind(.current)) }
        #expect(engine.root.path.isEmpty)
    }

    @Test func ancestorUnwindIncludesGlobalDescendants() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(AppModal())
        let lower = owner.current
        await owner.current.present(Lock())
        await owner.current.present(SecondFactor())
        #expect(await lower.unwind(.current))
        #expect(engine.root.path.isEmpty)
    }

    @Test func nativeSheetWritebackKeepsTheGlobalAndItsChild() async throws {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(AppModal())
        let modal = engine.currentRouteScope
        let binding = engine.routePresentationBinding(from: engine.root, matching: .sheet)
        await owner.current.present(AppDetail())
        let detail = engine.currentRouteScope
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        let unwind = engine.unwindRouteAction(from: lock)
        var result: String?
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(Lock.self, expecting: String.self) { result = $0 }.declaration
        ])
        await owner.current.present(Help())
        let child = engine.currentRouteScope

        binding.wrappedValue = nil
        try #require(!modal.belongs(to: engine.tree))
        #expect(!detail.belongs(to: engine.tree))
        #expect(engine.root.path.first === lock)
        #expect(lock.presentationOrigin === engine.root)
        #expect(engine.currentRouteScope === child)
        #expect(child.previousRouteScope === lock)
        #expect(engine.routePhase(for: child) == .active)
        #expect(await engine.unwindRouteAction(from: child)())
        #expect(engine.currentRouteScope === lock)
        #expect(engine.routePhase(for: lock) == .active)
        #expect(await unwind(payload: "unlocked"))
        #expect(result == "unlocked")
        #expect(engine.currentRouteScope === engine.root)
    }

    @Test func nativePopMovesAGlobalOutOfABranchOwnedByThePoppedDestination() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(Outside.self)) {
                Branches { Branch("detail") {} }
            }
            GlobalMap {
                testCover(testDestination(Lock.self)) { testSheet(testDestination(Help.self)) }
            }
        })
        let router = Router(engine: engine, scope: engine.root)
        await router.present(Outside())
        let detail = try #require(engine.root.path.last)
        let branch = try #require(detail.branchScopes["detail"])
        engine.routeScopeDidInstallInView(detail)
        await router.present(Lock())
        let lock = engine.currentRouteScope
        let close = engine.unwindRouteAction(from: lock)
        #expect(lock.path === branch.path)
        await engine.present(Help())
        let child = engine.currentRouteScope

        // The pushed view has already left when SwiftUI clears its binding.
        // iOS 17 ignores a nil write for a push that has never been installed.
        engine.routeScopeDidLeaveView(detail)
        engine.routePresentationBinding(from: engine.root, matching: .push).wrappedValue = nil
        #expect(!detail.belongs(to: engine.tree))
        #expect(!branch.belongs(to: engine.tree))
        #expect(branch.path.isEmpty)
        #expect(lock.path === engine.root.path)
        #expect(child.path === engine.root.path)
        #expect(lock.previousRouteScope === engine.root)
        #expect(child.previousRouteScope === lock)
        #expect(engine.root.modal === lock)
        #expect(lock.modal === child)
        #expect(engine.root.path.scopes.map(ObjectIdentifier.init) == [lock, child].map(ObjectIdentifier.init))
        #expect(engine.currentRouteScope === child)
        #expect(await close())
        #expect(engine.currentRouteScope === engine.root)
    }

    @Test func nativeAncestorDismissalNotifiesBeforeMovingTheGlobal() async throws {
        let owner = fixture(), engine = owner.engine
        var notified = false
        engine.root.installHookDeclarations(hookDeclarations: [UnwindHandler(AppModal.self) { [weak engine] in
            #expect(engine?.currentRouteScope.route is Lock)
            notified = true
        }.declaration])
        await owner.current.present(AppModal())
        let modal = engine.currentRouteScope
        await owner.current.present(Lock())

        engine.nativePresentationDidDismiss(modal)
        try await waitUntil { !modal.belongs(to: engine.tree) && !engine.isNavigating }
        #expect(notified)
        #expect(engine.currentRouteScope.route is Lock)
        #expect(engine.root.path.count == 1)
    }

    @Test func nativePopBeneathAGlobalPreservesItsCaptureAndResult() async throws {
        let owner = fixture(), engine = owner.engine
        let rootHost = installPresentationHost(engine.root, in: engine)
        await owner.root.present(Outside())
        let detail = engine.currentRouteScope
        installPresentationHost(detail, in: engine)
        let pop = engine.routePresentationBinding(from: engine.root, matching: .push)
        var popCount = 0
        var result: String?
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(Outside.self) { popCount += 1 }.declaration,
            UnwindHandler(Lock.self, expecting: String.self) { result = $0 }.declaration
        ])
        await owner.root.present(Lock())
        let lock = engine.currentRouteScope
        let unwind = owner.current
        let lifetime = NativePresentationLifetime()
        lifetime.synchronize(engine.routePresentation(from: engine.root, matching: .cover(.fade), hostedBy: rootHost))
        lifetime.didAdmitPresentation(of: ObjectIdentifier(lock))

        // Exercise the other ordering. iOS 17 defers this pop until the view exits.
        pop.wrappedValue = nil
        if engine.ios17NavigationStackPushWorkaround != nil {
            #expect(detail.belongs(to: engine.tree))
        }
        engine.routeScopeDidLeaveView(detail)
        try await waitUntil { !detail.belongs(to: engine.tree) }
        try await waitUntil { !engine.isNavigating }
        #expect(popCount == 1)
        #expect(engine.currentRouteScope === lock)
        #expect(engine.routePhase(for: lock) == .active)
        #expect(engine.routePresentation(from: engine.root, matching: .cover(.fade), hostedBy: rootHost)?.scope === lock)
        #expect(lifetime.isPresented)
        await owner.root.present(Lock())
        #expect(engine.currentRouteScope === lock)

        let close = Task { await unwind.unwind(.current, payload: "unlocked") }
        try await waitUntil { !lock.belongs(to: engine.tree) }
        lifetime.synchronize(nil)
        lifetime.completeDismissal(of: ObjectIdentifier(lock), in: engine)
        #expect(await close.value)
        #expect(result == "unlocked")
        #expect(engine.currentRouteScope === engine.root)
    }

    @Test func equalActiveGlobalRequestRetainsTheExactInstance() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        let result = await engine.requestRouteWhenReady(Lock(), origin: RouteRequestOrigin(scope: engine.root))
        #expect(result === lock)
        #expect(engine.currentRouteScope === lock)
        #expect(engine.root.path.count == 1)
    }

    @Test func newValueForTheCurrentGlobalReplacesItsExistingSlot() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(AppModal())
        let caller = engine.currentRouteScope
        await owner.current.present(SecondFactor(challenge: 1))
        let first = engine.currentRouteScope
        await owner.current.present(SecondFactor(challenge: 2))
        #expect((engine.currentRouteScope.route as? SecondFactor)?.challenge == 2)
        #expect(engine.currentRouteScope.presentationOrigin === caller)
        #expect(!first.belongs(to: engine.tree))
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === caller)
    }

    @Test func equalGlobalAncestorReusesTheInstanceAndRemovesDescendants() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(Help())
        await owner.current.present(Lock())
        #expect(engine.currentRouteScope === lock)
        #expect(engine.root.path.count == 1)
    }

    @Test func equalGlobalAncestorRemovesAnotherActiveGlobal() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(SecondFactor())
        let first = engine.currentRouteScope
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(SecondFactor())
        #expect(engine.currentRouteScope === first)
        #expect(engine.root.path.count == 1)
        #expect(!lock.belongs(to: engine.tree))
    }

    @Test func coveredLiveScopeCanDispatchActionsAndInvokeStoredInterceptors() async throws {
        let owner = fixture(), engine = owner.engine
        let recorder = GlobalActionRecorder()
        var captured: ActionInvocation<Void>?
        engine.root.installHookDeclarations(hookDeclarations: [ActionInterceptor(GlobalProbeAction.self) {
            captured = $0
        }.declaration])
        await owner.root.perform(GlobalProbeAction(recorder: recorder))
        let first = try #require(captured)
        await owner.root.present(Lock())
        try await first()
        #expect(recorder.calls == 1)
        captured = nil
        await owner.root.perform(GlobalProbeAction(recorder: recorder))
        let second = try #require(captured)
        try await second()
        #expect(recorder.calls == 2)
        #expect(engine.currentRouteScope.route is Lock)
    }

    @Test func removedRequestSourceCannotPresentAGlobal() async {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Outside())
        let captured = owner.current
        #expect(await captured.unwind(.current))
        await captured.present(SecondFactor())
        #expect(engine.root.path.isEmpty)
    }

    @Test func globalAndLocalCollisionDisablesBothDeclarations() async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Sheet(SecondFactor.self)
            GlobalMap { Sheet(SecondFactor.self) }
        } destinations: { RouteDestination(SecondFactor.self) { _, _ in EmptyView() } }, router: owner) { EmptyView() }
        await owner.root.present(SecondFactor())
        #expect(owner.engine.root.path.isEmpty)
    }

    @Test(arguments: [false, true])
    func childOfAGlobalConflictsWithAnotherGlobalInEitherOrder(globalFirst: Bool) async throws {
        let help = ModalRouteMap { Sheet(Help.self) }
        let engine = RouterEngine(routes: RootRouteMap {
            if globalFirst { GlobalMap { help } }
            GlobalMap {
                Cover(Lock.self) { help; Push(Child.self) }
            } destinations: {
                testDestination(Help.self)
                testDestination(Child.self)
            }
            if !globalFirst { GlobalMap { help } }
        } destinations: { testDestination(Lock.self) })
        let globals = try #require(engine.root.definitions.globals)
        let lock = try #require(globals.routeBinding(for: Lock.self)?.declaration)
        for definitions in [globals, lock.childScope] {
            guard case .conflict? = definitions.routeBinding(for: Help.self) else {
                Issue.record("Both placements of Help must be disabled")
                return
            }
        }
        await engine.present(Lock())
        let scope = try #require(engine.tree.rootPath.last)
        #expect(scope.definitions === lock.childScope)
        await engine.present(Help())
        #expect(engine.currentRouteScope === scope)
        await engine.present(Child())
        #expect(engine.currentRouteScope.route is Child)
        #expect(engine.currentRouteScope.routePresentation?.isGlobalRoute == false)
    }

    @Test func composedModalMapKeepsDestinationsAndGlobalMetadata() async {
        let owner = RootRouter()
        let feature = ModalRouteMap { Sheet(SecondFactor.self) } destinations: {
            RouteDestination(SecondFactor.self) { _, _ in EmptyView() }
        }
        _ = WithRouter(routes: RootRouteMap { GlobalMap { feature } }, router: owner) { EmptyView() }
        await owner.root.present(SecondFactor())
        #expect(owner.engine.currentRouteScope.routePresentation?.isGlobalRoute == true)
    }

    @Test func globalsDoNotActivateTheRequestersInactiveBranch() async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") {}
                Branch("settings") {}
            }
            GlobalMap { Sheet(SecondFactor.self) }
        } destinations: { RouteDestination(SecondFactor.self) { _, _ in EmptyView() } }, router: owner) { EmptyView() }
        let selection = owner.engine.root.activeBranch
        await owner.root.branch("settings").present(SecondFactor())
        #expect(owner.engine.root.activeBranch == selection)
        #expect(owner.engine.currentRouteScope.route is SecondFactor)
    }

    @Test(arguments: [false, true])
    func localSheetBelongsToThePushedScopeEvenWhenItsHostChanges(hasGlobals: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Sheet(AppModal.self)
            Branches {
                Branch("home") { Push(AppDetail.self) { Sheet(AppModal.self) } }
            }
            if hasGlobals { GlobalMap { Sheet(SecondFactor.self) } }
        } destinations: {
            RouteDestination(AppModal.self) { _, _ in EmptyView() }
            RouteDestination(AppDetail.self) { _, _ in EmptyView() }
            RouteDestination(SecondFactor.self) { _, _ in EmptyView() }
        })
        let home = try #require(engine.root.branchScopes["home"])
        installPresentationHost(engine.root, in: engine)
        installPresentationHost(home, in: engine)
        await engine.present(AppDetail())
        let detail = try #require(home.continuation)
        installPresentationHost(detail, in: engine)

        await engine.present(AppModal())
        let sheet = try #require(detail.continuation)
        #expect(sheet.presentationOrigin === detail)
        #expect(sheet.path === home.path)
        let host = hasGlobals ? engine.root : detail
        #expect(engine.routePresentation(from: host, matching: .sheet)?.scope === sheet)
        #expect(engine.routePresentation(from: hasGlobals ? detail : engine.root, matching: .sheet) == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func globalCoverKeepsItsLogicalPresenterWhileTheContainerHostsIt(branchMounted: Bool, hasUnmountedDetail: Bool) async throws {
        let owner = branchFixture(), engine = owner.engine, root = engine.root
        let home = try #require(root.branchScopes["home"])
        let settings = try #require(root.branchScopes["settings"])
        let rootHost = installPresentationHost(root, in: engine)
        if branchMounted { installPresentationHost(home, in: engine) }
        if hasUnmountedDetail { await owner.current.present(AppDetail()) }
        let foreground = engine.currentRouteScope
        let originalBranchPath = home.path.scopes.map(ObjectIdentifier.init)
        #expect(foreground.lifecycle.isAvailable == (branchMounted && !hasUnmountedDetail))

        await owner.current.present(StartupCover())
        let cover = engine.currentRouteScope
        let presenter = branchMounted ? foreground : root
        #expect(cover.route is StartupCover)
        #expect(cover.presentationOrigin === presenter)
        #expect(engine.routePresentationBinding(from: root, matching: .cover(.fade),
            hostedBy: rootHost).wrappedValue?.scope === cover)
        #expect(engine.routePresentation(from: home, matching: .cover(.fade)) == nil)
        #expect(root.activeBranch == AnyHashable("home"))
        let branchPath = branchMounted ? originalBranchPath + [ObjectIdentifier(cover)] : originalBranchPath
        #expect(home.path.scopes.map(ObjectIdentifier.init) == branchPath)
        #expect(settings.path.isEmpty)
        #expect(await owner.current.unwind(from: StartupCover.self))
        #expect(home.path.scopes.map(ObjectIdentifier.init) == originalBranchPath)
    }

    @Test func globalSheetWaitsForAMountingCoverInsteadOfReplacingIt() async throws {
        let owner = RootRouter(), engine = owner.engine, root = engine.root
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") { testCover(testDestination(AppModal.self)) }
                Branch("settings") {}
            }
            GlobalMap { testSheet(testDestination(SecondFactor.self)) }
        }, router: owner) { EmptyView() }
        let home = try #require(root.branchScopes["home"])
        let rootHost = installPresentationHost(root, in: engine)
        let homeHost = installPresentationHost(home, in: engine)

        await owner.current.present(AppModal())
        let cover = engine.currentRouteScope
        #expect(cover.route is AppModal)
        #expect(!cover.lifecycle.isAvailable)

        await owner.current.present(SecondFactor())
        let sheet = engine.currentRouteScope
        #expect(cover.belongs(to: engine.tree))
        #expect(sheet.route is SecondFactor)
        #expect(sheet.presentationOrigin === cover)
        #expect(engine.routePresentation(from: root, matching: .cover(.slide), hostedBy: rootHost)?.scope === cover)
        #expect(engine.routePresentation(from: home, matching: .sheet, hostedBy: homeHost) == nil)

        let coverHost = installPresentationHost(cover, in: engine)
        #expect(engine.routePresentation(from: cover, matching: .sheet, hostedBy: coverHost)?.scope === sheet)
    }

    @Test func globalSheetKeepsAMountingPushOnTheBranchPath() async throws {
        let owner = branchFixture(), engine = owner.engine, root = engine.root
        let home = try #require(root.branchScopes["home"])
        let rootHost = installPresentationHost(root, in: engine)
        let homeHost = installPresentationHost(home, in: engine)

        await owner.current.present(AppDetail())
        let detail = engine.currentRouteScope
        #expect(detail.route is AppDetail)
        #expect(!detail.lifecycle.isAvailable)

        await owner.current.present(SecondFactor())
        let sheet = engine.currentRouteScope
        #expect(sheet.route is SecondFactor)
        #expect(sheet.presentationOrigin === detail)
        #expect(home.path.first === detail)
        #expect(engine.routePresentation(from: home, matching: .push, hostedBy: homeHost)?.scope === detail)
        #expect(engine.routePresentation(from: home, matching: .sheet, hostedBy: homeHost) == nil)

        #expect(engine.routePresentation(from: root, matching: .sheet, hostedBy: rootHost)?.scope === sheet)
        #expect(await owner.current.unwind(from: SecondFactor.self))
        #expect(engine.currentRouteScope === detail)
    }

    @Test func globalSheetKeepsAMountingCoverAboveAMountedCover() async {
        let owner = RootRouter(), engine = owner.engine, root = engine.root
        _ = WithRouter(routes: RootRouteMap {
            testCover(testDestination(AppModal.self)) { testCover(testDestination(SecondLock.self)) }
            GlobalMap { testSheet(testDestination(SecondFactor.self)) }
        }, router: owner) { EmptyView() }
        installPresentationHost(root, in: engine)

        await owner.current.present(AppModal())
        let outer = engine.currentRouteScope
        let outerHost = installPresentationHost(outer, in: engine)
        await owner.current.present(SecondLock())
        let inner = engine.currentRouteScope
        #expect(inner.route is SecondLock)
        #expect(!inner.lifecycle.isAvailable)

        await owner.current.present(SecondFactor())
        let sheet = engine.currentRouteScope
        #expect(sheet.route is SecondFactor)
        #expect(sheet.presentationOrigin === inner)
        #expect(root.modal === outer)
        #expect(outer.modal === inner)
        #expect(inner.modal === sheet)
        #expect(engine.routePresentation(from: outer, matching: .cover(.slide), hostedBy: outerHost)?.scope === inner)

        let innerHost = installPresentationHost(inner, in: engine)
        #expect(engine.routePresentation(from: inner, matching: .sheet, hostedBy: innerHost)?.scope === sheet)
    }

    @Test func mountingBranchKeepsTheFallbackCoverAndItsReplacementInTheRootSlot() async throws {
        let owner = branchFixture(), engine = owner.engine, root = engine.root
        let home = try #require(root.branchScopes["home"])
        let rootHost = installPresentationHost(root, in: engine)
        await owner.current.present(StartupCover())
        let first = try #require(root.path.first)
        installPresentationHost(home, in: engine)
        #expect(engine.currentRouteScope === first)

        await owner.current.present(StartupCover())
        #expect(engine.currentRouteScope === first)
        #expect(engine.routePresentation(from: root, matching: .cover(.fade), hostedBy: rootHost)?.scope === first)

        await owner.current.present(StartupCover(message: 1))
        let replacement = engine.currentRouteScope
        #expect((replacement.route as? StartupCover)?.message == 1)
        #expect(replacement.presentationOrigin === root)
        #expect(root.path.last === replacement)
        #expect(root.path.count == 1)
        #expect(!first.belongs(to: engine.tree))
        #expect(await owner.current.unwind(from: StartupCover.self))
        #expect(root.path.isEmpty)
        #expect(engine.currentRouteScope === home)
    }

    @Test func globalSheetStacksAboveTheFallbackCoverAndResetDismissesBoth() async throws {
        let owner = branchFixture(), engine = owner.engine, root = engine.root
        let home = try #require(root.branchScopes["home"])
        installPresentationHost(root, in: engine)
        await owner.current.present(StartupCover())
        let cover = try #require(root.path.first)
        let coverHost = installPresentationHost(cover, in: engine)

        await owner.root.present(SecondFactor())
        let sheet = engine.currentRouteScope
        #expect(sheet.route is SecondFactor)
        #expect(sheet.presentationOrigin === cover)
        #expect(engine.routePresentation(from: cover, matching: .sheet, hostedBy: coverHost)?.scope === sheet)
        #expect(root.modal === cover)
        #expect(cover.modal === sheet)
        #expect(home.path.isEmpty)

        // Model-only host teardown is driven explicitly, without a SwiftUI window.
        engine.routeScopeDidLeaveView(cover)
        #expect(await owner.current.resetToRoot())
        #expect(root.path.isEmpty)
        #expect(engine.currentRouteScope === home)
    }

    private func branchFixture() -> RootRouter {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") { testPush(testDestination(AppDetail.self)) }
                Branch("settings") {}
            }
            GlobalMap {
                testCover(testDestination(StartupCover.self), transition: .fade)
                testSheet(testDestination(SecondFactor.self))
            }
        }, router: owner) { EmptyView() }
        return owner
    }

    @discardableResult
    private func installPresentationHost(_ scope: RouteScope, in engine: RouterEngine) -> RouteScopeAttachment.ID {
        let id = RouteScopeAttachment.ID()
        engine.routeScopeDidInstallInView(scope)
        scope.setRoutingHost(.automatic, for: id)
        return id
    }

    @Test func globalRequestUsesTheSelectedBranchAfterBranchModalDismissal() async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") { Sheet(AppModal.self) }
                Branch("settings") {}
            }
            GlobalMap { Sheet(SecondFactor.self) }
        } destinations: {
            RouteDestination(AppModal.self) { _, _ in EmptyView() }
            RouteDestination(SecondFactor.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.branch("home").present(AppModal())
        let outgoing = owner.engine.currentRouteScope
        #expect(await owner.engine.activateBranch("settings", in: owner.engine.root))
        let settings = owner.engine.root.branchScopes["settings"]!
        #expect(owner.engine.currentRouteScope === settings)
        #expect(!outgoing.belongs(to: owner.engine.tree))
        await owner.root.present(SecondFactor())
        #expect(owner.engine.currentRouteScope.presentationOrigin === settings)
        #expect(owner.engine.root.activeBranch == AnyHashable("settings"))
    }

    @Test func suspendedResolutionNavigatesAfterReturningToAnActiveGlobal() async throws {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let lock = engine.currentRouteScope
        await owner.current.present(Help())
        let gate = GlobalResolutionGate()
        let request = Task { await owner.root.present(SuspendedOutside(gate: gate)) }
        try await waitUntil { gate.continuation != nil }
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === lock)
        gate.release()
        await request.value
        #expect(engine.currentRouteScope.route is Outside)
        #expect(!lock.belongs(to: engine.tree))
        #expect(engine.pendingRoute == nil)
    }

    @Test func suspendedRootResolutionSurvivesExplicitGlobalDismissal() async throws {
        let owner = fixture(), engine = owner.engine
        await owner.current.present(Lock())
        let gate = GlobalResolutionGate()
        let request = Task { await owner.root.present(SuspendedOutside(gate: gate)) }
        try await waitUntil { gate.continuation != nil }
        #expect(await owner.current.unwind(.current))
        gate.release()
        await request.value
        #expect(engine.currentRouteScope.route is Outside)
    }

    @Test(arguments: [RoutePresentationKind.sheet, .cover(.slide)])
    func nativeModalDismissalRehostsTheSameGlobalAfterTeardown(style: RoutePresentationKind) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            if style == .sheet { testSheet(testDestination(AppModal.self)) }
            else { testCover(testDestination(AppModal.self)) }
            GlobalMap {
                testCover(testDestination(Lock.self)) { testSheet(testDestination(Help.self)) }
            }
        })
        let router = Router(engine: engine, scope: engine.root)
        var dismissals = 0
        var result: String?
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(AppModal.self) { dismissals += 1 }.declaration,
            UnwindHandler(Lock.self, expecting: String.self) { result = $0 }.declaration
        ])
        await router.present(AppModal())
        let lower = engine.currentRouteScope
        let lifetime = NativePresentationLifetime()
        lifetime.synchronize(.init(scope: lower))
        let lowerID = ObjectIdentifier(lower)
        lifetime.didAdmitPresentation(of: lowerID)
        await router.present(Lock())
        let global = engine.currentRouteScope
        let unwind = engine.unwindRouteAction(from: global)
        let oldNative = NativePresentationLifetime()
        oldNative.synchronize(.init(scope: global))
        oldNative.didAdmitPresentation(of: ObjectIdentifier(global))
        await Router(engine: engine, scope: global).present(Help())
        let child = engine.currentRouteScope
        let oldChild = NativePresentationLifetime()
        oldChild.synchronize(.init(scope: child))
        oldChild.didAdmitPresentation(of: ObjectIdentifier(child))

        lifetime.requestDismissal(of: lowerID, in: engine)
        // SwiftUI can report the child's exit before the lower handler commits.
        oldChild.completeDismissal(of: ObjectIdentifier(child), in: engine)
        try await waitUntil { !lower.belongs(to: engine.tree) }
        #expect(dismissals == 1)
        #expect(!lifetime.isPresented)
        #expect(engine.currentRouteScope === child)
        #expect(engine.routePresentation(from: engine.root, matching: .cover(.slide)) == nil)
        lifetime.completeDismissal(of: lowerID, in: engine)
        try await waitUntil { !engine.isNavigating }

        let replacementHost = NativePresentationLifetime()
        replacementHost.synchronize(engine.routePresentation(from: engine.root, matching: .cover(.slide)))
        #expect(replacementHost.presentation?.scope === global)
        oldNative.completeDismissal(of: ObjectIdentifier(global), in: engine)
        #expect(global.belongs(to: engine.tree))
        #expect(engine.currentRouteScope === child)
        #expect(await engine.unwindRouteAction(from: child)())
        #expect(engine.currentRouteScope === global)
        #expect(engine.routePhase(for: global) == .active)
        await router.present(Lock())
        #expect(engine.currentRouteScope === global)
        let dismissal = Task { await unwind(payload: "unlocked") }
        try await waitUntil { !global.belongs(to: engine.tree) }
        replacementHost.synchronize(nil)
        #expect(await dismissal.value)
        #expect(result == "unlocked")
        #expect(engine.currentRouteScope === engine.root)
    }

    @Test(arguments: [false, true])
    func globalOverBranchSheetUsesSelectionAtNativeCompletion(returnHome: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("home") { testSheet(testDestination(AppModal.self)) }
                Branch("settings") {}
            }
            GlobalMap {
                testCover(testDestination(Lock.self))
                testSheet(testDestination(SecondFactor.self))
            }
        })
        let root = Router(engine: engine, scope: engine.root)
        let home = try #require(engine.root.branchScopes["home"])
        let settings = try #require(engine.root.branchScopes["settings"])
        await root.branch("home").present(AppModal())
        let sheet = engine.currentRouteScope
        var result: String?
        var sheetDismissals = 0
        sheet.installHookDeclarations(sourceID: "unlock", hookDeclarations: [
            UnwindHandler(Lock.self, expecting: String.self) { result = $0 }.declaration
        ])
        home.installHookDeclarations(sourceID: "dismiss-sheet", hookDeclarations: [
            UnwindHandler(AppModal.self) { sheetDismissals += 1 }.declaration
        ])
        await root.present(Lock())
        let lock = engine.currentRouteScope
        let unwindLock = engine.unwindRouteAction(from: lock)
        let nativeLock = NativePresentationLifetime()
        nativeLock.synchronize(.init(scope: lock))
        nativeLock.didAdmitPresentation(of: ObjectIdentifier(lock))
        await root.present(SecondFactor())
        let factor = engine.currentRouteScope

        #expect(await engine.activateBranch("settings", in: engine.root))
        #expect(engine.routePresentation(from: home, matching: .sheet)?.scope === sheet)
        #expect(engine.currentRouteScope === factor)
        #expect(engine.routePhase(for: factor) == .active)
        #expect(await engine.unwindRouteAction(from: factor)())
        #expect(engine.currentRouteScope === lock)
        #expect(engine.routePhase(for: lock) == .active)
        #expect(engine.routePresentation(from: home, matching: .sheet)?.scope === sheet)

        let unlock = Task { await unwindLock(payload: "unlocked") }
        for _ in 0..<1000 where lock.belongs(to: engine.tree) { await Task.yield() }
        #expect(result == "unlocked")
        #expect(!lock.belongs(to: engine.tree))
        #expect(sheet.belongs(to: engine.tree))
        #expect(engine.routePresentation(from: home, matching: .sheet)?.scope === sheet)
        if returnHome { #expect(await engine.activateBranch("home", in: engine.root)) }
        nativeLock.synchronize(nil)
        nativeLock.completeDismissal(of: ObjectIdentifier(lock), in: engine)
        #expect(await unlock.value)
        #expect(sheetDismissals == 0)
        #expect(sheet.belongs(to: engine.tree) == returnHome)
        #expect(engine.currentRouteScope === (returnHome ? sheet : settings))
        #expect(home.path.isEmpty == !returnHome)
    }

    @Test func replacingAGlobalKeepsTheSameSheetUntilItsBranchReturns() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("home") { testSheet(testDestination(AppModal.self)) }
                Branch("settings") {}
            }
            GlobalMap { testSheet(testDestination(SecondFactor.self)) }
        })
        let root = Router(engine: engine, scope: engine.root)
        await root.branch("home").present(AppModal())
        let sheet = try #require(engine.root.modal)
        await root.present(SecondFactor(challenge: 1))
        #expect(await engine.activateBranch("settings", in: engine.root))
        await root.present(SecondFactor(challenge: 2))
        let replacement = try #require(sheet.modal)
        #expect((replacement.route as? SecondFactor)?.challenge == 2)
        #expect(engine.root.modal === sheet)
        #expect(await engine.activateBranch("home", in: engine.root))
        #expect(await engine.unwindRouteAction(from: replacement)())
        #expect(engine.currentRouteScope === sheet)
        #expect(await engine.activateBranch("settings", in: engine.root))
        #expect(!sheet.belongs(to: engine.tree))
    }

    @Test func nativeDismissalOfDeselectedSheetKeepsItsGlobalAndOriginalPush() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("home") {
                    testPush(testDestination(AppDetail.self)) { testSheet(testDestination(AppModal.self)) }
                }
                Branch("settings") {}
            }
            GlobalMap { testCover(testDestination(Lock.self)) }
        })
        let root = Router(engine: engine, scope: engine.root)
        await root.branch("home").present(AppDetail())
        let detail = engine.currentRouteScope
        var dismissals = 0
        detail.installHookDeclarations(hookDeclarations: [UnwindHandler(AppModal.self) { dismissals += 1 }.declaration])
        await root.branch("home").present(AppModal())
        let sheet = try #require(engine.root.modal)
        await root.present(Lock())
        let lock = engine.currentRouteScope
        let unlock = engine.unwindRouteAction(from: lock)
        #expect(await engine.activateBranch("settings", in: engine.root))

        engine.nativePresentationDidDismiss(sheet)
        try await waitUntil { !engine.isNavigating }
        #expect(dismissals == 1)
        #expect(!sheet.belongs(to: engine.tree))
        #expect(engine.currentRouteScope === lock)
        #expect(await unlock())
        #expect(engine.currentRouteScope === engine.root.branchScopes["settings"])
        #expect(await engine.activateBranch("home", in: engine.root))
        #expect(engine.currentRouteScope === detail)
    }

    @Test func coveredBranchRequestCanActivateItsTargetAndPresentAnotherGlobal() async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") {}
                Branch("settings") { Push(Outside.self) }
            }
            GlobalMap { Cover(Lock.self); Sheet(SecondFactor.self) }
        } destinations: {
            RouteDestination(Outside.self) { _, _ in EmptyView() }
            RouteDestination(Lock.self) { _, _ in EmptyView() }
            RouteDestination(SecondFactor.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.present(Lock())
        let lock = owner.engine.currentRouteScope
        await owner.root.branch("settings").present(Outside())
        #expect(owner.engine.root.activeBranch == AnyHashable("settings"))
        let detail = owner.engine.root.branchScopes["settings"]?.path.last
        #expect(detail?.route is Outside)
        #expect(owner.engine.currentRouteScope === lock)
        #expect(owner.engine.routePhase(for: lock) == .active)
        await owner.root.present(SecondFactor())
        #expect(owner.engine.currentRouteScope.presentationOrigin === lock)
        #expect(lock.belongs(to: owner.engine.tree))
        #expect(await owner.current.unwind(from: Lock.self))
        #expect(owner.engine.currentRouteScope === detail)
    }

    @Test func branchPresentationKeepsAGlobalHostedByTheContainer() async throws {
        let owner = branchFixture(), engine = owner.engine
        let home = try #require(engine.root.branchScopes["home"])
        let settings = try #require(engine.root.branchScopes["settings"])
        installPresentationHost(engine.root, in: engine)
        installPresentationHost(home, in: engine)
        #expect(await engine.activateBranch("settings", in: engine.root))
        await owner.root.present(StartupCover())
        let cover = engine.currentRouteScope
        try #require(cover.presentationOrigin === engine.root)

        await owner.root.present(AppDetail())
        #expect(engine.root.activeBranch == AnyHashable("home"))
        #expect(home.path.last?.route is AppDetail)
        #expect(engine.currentRouteScope === cover)
        #expect(engine.routePhase(for: cover) == .active)
        #expect(await owner.current.unwind(.current))
        #expect(engine.currentRouteScope === home.path.last)
        #expect(settings.path.isEmpty)
    }

    @Test(arguments: [false, true])
    func declaredChildrenOfAGlobalRemainAvailableInsideABranch(push: Bool) async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Branches {
                Branch("home") {}
                Branch("settings") {}
            }
            GlobalMap {
                Cover(Lock.self) { Sheet(Help.self); Push(Child.self) }
            }
        } destinations: {
            RouteDestination(Lock.self) { _, _ in EmptyView() }
            RouteDestination(Help.self) { _, _ in EmptyView() }
            RouteDestination(Child.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.present(Lock())
        let lock = owner.engine.currentRouteScope
        if push { await owner.current.present(Child()) }
        else { await owner.current.present(Help()) }
        #expect(owner.engine.root.activeBranch == AnyHashable("home"))
        #expect(owner.engine.currentRouteScope !== lock)
        #expect(lock.belongs(to: owner.engine.tree))
        #expect(owner.engine.routePhase(for: lock) == .inactive)
    }

    @Test func aGlobalOwningBranchesCanBeRemovedThroughOrdinaryNavigation() async {
        let owner = RootRouter()
        _ = WithRouter(routes: RootRouteMap {
            Push(Outside.self)
            GlobalMap {
                Cover(Lock.self) {
                    Branches(concurrent: true) {
                        Branch("leading") {}
                        Branch("trailing") {}
                    }
                }
            }
        } destinations: {
            RouteDestination(Outside.self) { _, _ in EmptyView() }
            RouteDestination(Lock.self) { _, _ in EmptyView() }
        }, router: owner) { EmptyView() }
        await owner.root.present(Lock())
        let lock = owner.engine.root.path.last!
        #expect(owner.engine.routePhase(for: lock) == .inactive)
        #expect(lock.branchScopes.values.allSatisfy { owner.engine.routePhase(for: $0) == .active })
        await owner.root.present(Outside())
        #expect(!lock.belongs(to: owner.engine.tree))
    }

    #if DEBUG
    @Test func adoptedMapTraceShowsGlobalsWithoutBuildingViews() {
        var builds = 0
        let engine = RouterEngine(routes: RootRouteMap {
            GlobalMap { Cover(Lock.self) }
        } destinations: {
            RouteDestination(Lock.self) { _, _ in builds += 1; return EmptyView() }
        })
        #expect(engine.root.definitions.departureMapTrace.contains("global"))
        #expect(builds == 0)
    }

    #endif

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(condition())
    }
}

private struct Lock: Route, Equatable {}
private struct SecondLock: Route, Equatable {}
private struct SecondFactor: Route, Equatable { var challenge = 0 }
private struct Help: Route, Equatable {}
private struct Child: Route, Equatable {}
private struct Outside: Route, Equatable {}
private struct AppModal: Route, Equatable {}
private struct AppDetail: Route, Equatable {}
private struct StartupCover: Route, Equatable { var message = 0 }

@MainActor private final class GlobalActionRecorder { var calls = 0 }

private struct GlobalProbeAction: Action {
    let recorder: GlobalActionRecorder
    func attemptAction(in context: ActionContext) async throws(ActionInvocationError) {
        recorder.calls += 1
    }
}

@MainActor private final class GlobalResolutionGate {
    var continuation: CheckedContinuation<Void, Never>?
    func pause() async { await withCheckedContinuation { continuation = $0 } }
    func release() { let pending = continuation; continuation = nil; pending?.resume() }
}

private struct SuspendedOutside: Route {
    let gate: GlobalResolutionGate
    func resolveRoute() async -> RouteResolution {
        await gate.pause()
        return .reroute(Outside())
    }
}

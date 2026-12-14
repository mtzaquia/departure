import SwiftUI
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConcurrentResolutionProbeTests {
    @Test
    func olderResolutionCannotOvertakeANewerPresentation() async {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SlowProbeRoute.self))
            testSheet(testDestination(SettingsRoute.self))
        })
        let router = Router(engine: engine, scope: engine.root)
        let gate = ProbeResolutionGate()
        let first = Task { await router.present(SlowProbeRoute(gate: gate)) }
        await gate.waitForStart()

        var latestFinished = false
        let latest = Task {
            await router.present(SettingsRoute())
            latestFinished = true
        }
        for _ in 0..<1000 where !latestFinished && engine.pendingRoute == nil {
            await Task.yield()
        }
        #expect(!latestFinished)
        #expect(engine.tree.rootPath.count == 0)

        gate.release()
        await first.value
        await latest.value
        #expect(engine.tree.rootPath.count == 1)
        #expect(engine.tree.rootPath.last?.route is SettingsRoute)
    }

    @Test func latestWaitingRequestSupersedesWithoutResolvingAndReturnsTheExactScope() async throws {
        let engine = fixture()
        let origin = RouteRequestOrigin(scope: engine.root)
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let first = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate), origin: origin) }
        await gate.waitForStart()
        let middle = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "middle", recorder: recorder), origin: origin) }
        try await waitUntil { engine.waitingRequest?.route is CountingProbeRoute }
        let latest = Task { await engine.requestRouteWhenReady(SettingsRoute(), origin: origin) }
        try await waitUntil { engine.waitingRequest?.route is SettingsRoute }
        #expect(await middle.value == nil)
        #expect(recorder.names.isEmpty)
        #expect(engine.tree.rootPath.isEmpty)
        #expect(!engine.isNavigating)
        gate.release()
        let firstScope = try #require(await first.value)
        #expect(firstScope.route is SlowProbeRoute)
        let latestScope = try #require(await latest.value)
        #expect(latestScope === engine.tree.rootPath.last)
        #expect(latestScope !== firstScope)
        #expect(latestScope.route is SettingsRoute)
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test(arguments: [false, true])
    func cancellationBelongsToTheActiveOrWaitingCaller(cancelActive: Bool) async throws {
        let engine = fixture()
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let origin = RouteRequestOrigin(scope: engine.root)
        let first = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate), origin: origin) }
        await gate.waitForStart()
        let next = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "next", recorder: recorder), origin: origin) }
        try await waitUntil { engine.waitingRequest != nil }
        if cancelActive { first.cancel() }
        else {
            next.cancel()
            #expect(await next.value == nil)
            #expect(engine.waitingRequest == nil)
        }
        #expect(recorder.names.isEmpty)
        #expect(engine.isPresentationRequestInProgress)
        gate.release()
        let firstScope = await first.value
        let nextScope = await next.value
        #expect((firstScope == nil) == cancelActive)
        #expect((nextScope == nil) == !cancelActive)
        #expect(recorder.names == (cancelActive ? ["next"] : []))
        #expect(!engine.isPresentationRequestInProgress)
        #expect(engine.waitingRequest == nil)
        #expect(await engine.requestRouteWhenReady(SettingsRoute(), origin: origin) === engine.tree.rootPath.last)
    }

    @Test func reroutingKeepsAdmissionForTheWholeResolutionChain() async throws {
        let engine = fixture()
        let origin = RouteRequestOrigin(scope: engine.root)
        let firstGate = ProbeResolutionGate(), finalGate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let first = Task { await engine.requestRouteWhenReady(SlowReroutingProbeRoute(gate: firstGate, next: finalGate), origin: origin) }
        await firstGate.waitForStart()
        let next = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "next", recorder: recorder), origin: origin) }
        try await waitUntil { engine.waitingRequest != nil }
        firstGate.release()
        await finalGate.waitForStart()
        #expect(recorder.names.isEmpty)
        #expect(engine.tree.rootPath.isEmpty)
        finalGate.release()
        #expect(await first.value?.route is SlowProbeRoute)
        #expect(await next.value === engine.tree.rootPath.last)
        #expect(recorder.names == ["next"])
        #expect(firstGate.resolutionCount == 1)
        #expect(finalGate.resolutionCount == 1)
    }

    @Test func cancellingResolutionDoesNotStartAReroutedResolver() async throws {
        let engine = fixture()
        let firstGate = ProbeResolutionGate(), finalGate = ProbeResolutionGate()
        let first = Task { await engine.requestRouteWhenReady(SlowReroutingProbeRoute(gate: firstGate, next: finalGate)) }
        await firstGate.waitForStart()
        first.cancel()
        firstGate.release()
        #expect(await first.value == nil)
        #expect(finalGate.resolutionCount == 0)
        #expect(!engine.isPresentationRequestInProgress)
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test func bufferedResolutionKeepsTheWaitingCallersTaskContext() async throws {
        let engine = fixture()
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let first = Task {
            await ProbeTaskContext.$name.withValue("active") { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate)) }
        }
        await gate.waitForStart()
        let next = Task {
            await ProbeTaskContext.$name.withValue("waiting") {
                await engine.requestRouteWhenReady(CountingProbeRoute(name: "next", recorder: recorder))
            }
        }
        try await waitUntil { engine.waitingRequest != nil }
        gate.release()
        _ = await first.value
        #expect(await next.value === engine.tree.rootPath.last)
        #expect(recorder.contexts == ["waiting"])
    }

    @Test func droppingAnActiveRequestReleasesAdmissionForItsLatestWaiter() async throws {
        let engine = fixture()
        let gate = ProbeResolutionGate()
        let first = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate, outcome: .drop)) }
        await gate.waitForStart()
        let latest = Task { await engine.requestRouteWhenReady(SettingsRoute()) }
        try await waitUntil { engine.waitingRequest != nil }
        gate.release()
        #expect(await first.value == nil)
        #expect(await latest.value === engine.tree.rootPath.last)
        #expect(engine.tree.rootPath.last?.route is SettingsRoute)
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test(arguments: [false, true])
    func grantedWaiterKeepsItsTurnAndItsOwnCancellation(cancelGranted: Bool) async throws {
        let engine = fixture()
        let origin = RouteRequestOrigin(scope: engine.root)
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        var waiting: Task<RouteScope?, Never>?
        var newest: Task<RouteScope?, Never>?
        let first = Task {
            let scope = await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate), origin: origin)
            if cancelGranted { waiting?.cancel() }
            newest = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "newest", recorder: recorder), origin: origin) }
            return scope
        }
        await gate.waitForStart()
        waiting = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "granted", recorder: recorder), origin: origin) }
        try await waitUntil { engine.waitingRequest != nil }
        gate.release()
        #expect(await first.value?.route is SlowProbeRoute)
        let grantedResult = await waiting?.value
        #expect((grantedResult == nil) == cancelGranted)
        let latest = try #require(newest)
        #expect(await latest.value === engine.tree.rootPath.last)
        #expect(recorder.names == (cancelGranted ? ["newest"] : ["granted", "newest"]))
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test func waitingRequestFromARemovedScopeNeverResolves() async throws {
        let engine = fixture()
        let root = Router(engine: engine, scope: engine.root)
        await root.present(HomeDetailRoute())
        let old = try #require(engine.tree.rootPath.last)
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let first = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate), origin: RouteRequestOrigin(scope: engine.root)) }
        await gate.waitForStart()
        let next = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "removed", recorder: recorder), origin: RouteRequestOrigin(scope: old)) }
        try await waitUntil { engine.waitingRequest != nil }
        #expect(await root.resetToRoot())
        gate.release()
        #expect(await first.value?.route is SlowProbeRoute)
        #expect(await next.value == nil)
        #expect(recorder.names.isEmpty)
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test func latestRequestsDuringUnwindSupersedeWithoutResolvingOrDelayingUnwind() async throws {
        let engine = fixture()
        let origin = RouteRequestOrigin(scope: engine.root)
        await engine.present(SettingsRoute())
        let old = try #require(engine.tree.rootPath.last)
        engine.routeScopeDidInstallInView(old)
        let gate = ProbeResolutionGate()
        let recorder = ResolutionRecorder()
        let first = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate), origin: origin) }
        await gate.waitForStart()
        let unwind = Task { await Router(engine: engine, scope: old).resetToRoot() }
        try await waitUntil { engine.tree.rootPath.isEmpty }
        let middle = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "middle", recorder: recorder), origin: origin) }
        try await waitUntil { engine.waitingRequest != nil }
        gate.release()
        #expect(await first.value == nil)
        try await waitUntil { engine.presentationAdmission == nil && engine.waitingRequest?.route is CountingProbeRoute }
        let latestGate = ProbeResolutionGate()
        let latest = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: latestGate), origin: origin) }
        try await waitUntil { engine.waitingRequest?.route is SlowProbeRoute }
        #expect(await middle.value == nil)
        #expect(recorder.names.isEmpty)
        #expect(latestGate.resolutionCount == 0)
        engine.routeScopeDidLeaveView(old)
        await latestGate.waitForStart()
        #expect(await unwind.value)
        #expect(!engine.isNavigating)
        latestGate.release()
        #expect(await latest.value === engine.tree.rootPath.last)
        #expect(engine.pendingRoute == nil)
        #expect(engine.waitingRequest == nil)
    }

    @Test(arguments: [Contender.dropped, .unmapped, .invalidSelection, .cancelled, .accepted, .slow])
    func committedModalReplacementYieldsOnlyToAnEligibleContender(contender: Contender) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SettingsRoute.self))
            testSheet(testDestination(LoginRoute.self))
            testSheet(testDestination(SlowProbeRoute.self))
            if contender == .invalidSelection {
                Branches {
                    Branch("home") {}
                    Branch("other") { testSheet(testDestination(OtherProbeRoute.self)) }
                }
            }
        })
        if contender == .invalidSelection {
            engine.root.setRoutingHost(.branch(AnyRouteBranchSelection(Binding.constant(0))), for: RouteScopeAttachment.ID())
        }
        let origin = RouteRequestOrigin(scope: engine.root)
        await engine.present(SettingsRoute())
        let outgoing = try #require(engine.routePresentation(from: engine.root, matching: .sheet))
        let lifetime = NativePresentationLifetime()
        lifetime.synchronize(outgoing)
        lifetime.didAdmitPresentation(of: outgoing.id)
        defer { lifetime.completeDismissal(of: outgoing.id, in: engine) }
        let accepted = Task { await engine.requestRouteWhenReady(LoginRoute(), origin: origin) }
        try await waitUntil { engine.pendingPresentation?.route is LoginRoute }

        let gate = ProbeResolutionGate()
        defer { gate.release() }
        let newcomer = Task {
            if contender == .unmapped || contender == .invalidSelection {
                return await engine.requestRouteWhenReady(OtherProbeRoute(gate: gate), origin: origin)
            }
            return await engine.requestRouteWhenReady(
                SlowProbeRoute(gate: gate, outcome: contender == .dropped ? .drop : .allow), origin: origin)
        }
        try await waitUntil { gate.resolutionCount == 1 }
        #expect(engine.pendingPresentation?.route is LoginRoute)
        if contender != .slow { gate.release() }
        if contender == .dropped {
            #expect(await newcomer.value == nil)
        } else if contender != .slow {
            try await waitUntil { engine.presentationAdmission?.isWaitingToCommit == true }
            if contender == .cancelled {
                newcomer.cancel()
                #expect(await newcomer.value == nil)
            }
        }

        lifetime.synchronize(nil)
        lifetime.completeDismissal(of: outgoing.id, in: engine)
        if contender == .accepted {
            #expect(await accepted.value == nil)
        } else {
            let first = try #require(await accepted.value)
            #expect(first.route is LoginRoute)
            #expect(first === engine.tree.rootPath.last)
        }
        if contender == .slow { gate.release() }
        let result = await newcomer.value
        if contender == .accepted || contender == .slow {
            #expect(result?.route is SlowProbeRoute)
            #expect(result === engine.tree.rootPath.last)
        } else {
            #expect(result == nil)
            #expect(engine.tree.rootPath.last?.route is LoginRoute)
        }
        if contender == .invalidSelection {
            #expect(engine.root.activeBranch == AnyHashable("home"))
        }
        #expect(gate.resolutionCount == 1)
        #expect(engine.pendingRoute == nil)
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test(arguments: [Contender.dropped, .accepted])
    func contenderDuringBranchDismissalMustBeAcceptedToReplaceAPendingPush(contender: Contender) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SlowProbeRoute.self))
            Branches {
                Branch("first") { testSheet(testDestination(SettingsRoute.self)) }
                Branch("second") { testPush(testDestination(HomeDetailRoute.self)) }
            }
        })
        let origin = RouteRequestOrigin(scope: engine.root)
        let home = try #require(engine.root.branchScopes["first"])
        await engine.present(SettingsRoute())
        let outgoing = try #require(engine.routePresentation(from: home, matching: .sheet))
        let lifetime = NativePresentationLifetime()
        lifetime.synchronize(outgoing)
        lifetime.didAdmitPresentation(of: outgoing.id)
        defer { lifetime.completeDismissal(of: outgoing.id, in: engine) }
        let push = Task { await engine.requestRouteWhenReady(HomeDetailRoute(), origin: origin) }
        try await waitUntil { engine.root.activeBranch == AnyHashable("second") && engine.isNavigating }

        let gate = ProbeResolutionGate()
        defer { gate.release() }
        let newcomer = Task { await engine.requestRouteWhenReady(
            SlowProbeRoute(gate: gate, outcome: contender == .dropped ? .drop : .allow), origin: origin)
        }
        try await waitUntil { gate.resolutionCount == 1 }
        gate.release()
        if contender == .dropped {
            #expect(await newcomer.value == nil)
        } else {
            try await waitUntil { engine.presentationAdmission?.isWaitingToCommit == true }
        }

        lifetime.synchronize(nil)
        lifetime.completeDismissal(of: outgoing.id, in: engine)
        if contender == .accepted {
            #expect(await push.value == nil)
            #expect(await newcomer.value === engine.currentRouteScope)
            #expect(engine.currentRouteScope.route is SlowProbeRoute)
        } else {
            #expect(await push.value === engine.currentRouteScope)
            #expect(engine.currentRouteScope.route is HomeDetailRoute)
        }
    }

    @Test func reroutedInsertionFinishesWhileAnotherCallerResolves() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("first") {}
                Branch("second") { testPush(testDestination(SettingsRoute.self)) }
            }
        })
        engine.routeScopeDidInstallInView(engine.root)
        let branch = try #require(engine.root.branchScopes["second"])
        let origin = RouteRequestOrigin(scope: engine.root)
        let redirect = ProbeResolutionGate()
        let first = Task {
            await engine.requestRouteWhenReady(
                SlowProbeRoute(gate: redirect, outcome: .reroute(SettingsRoute())), origin: origin)
        }
        defer { first.cancel() }
        await redirect.waitForStart()
        redirect.release()
        try await waitUntil { engine.pendingPresentation?.isWaitingForHost == true }
        let owner = try #require(engine.acceptedPresentationRequest)
        #expect(owner.route is SlowProbeRoute)
        #expect(owner.pendingPresentation?.route is SettingsRoute)

        let gate = ProbeResolutionGate()
        let next = Task { await engine.requestRouteWhenReady(SlowProbeRoute(gate: gate, outcome: .drop), origin: origin) }
        defer { gate.release() }
        await gate.waitForStart()
        let resolver = try #require(engine.presentationAdmission)
        #expect(resolver !== owner)
        #expect(resolver.pendingPresentation == nil)

        engine.routeScopeDidInstallInView(branch)
        try await waitUntil { engine.acceptedPresentationRequest == nil }
        let inserted = try #require(await first.value)
        #expect(inserted === branch.path.last)
        #expect(inserted.route is SettingsRoute)
        #expect(owner.pendingPresentation == nil)
        #expect(engine.presentationAdmission === resolver)
        gate.release()
        #expect(await next.value == nil)
        #expect(!engine.isPresentationRequestInProgress)
    }

    @Test(arguments: [Contender.dropped, .accepted, .cancelled, .none])
    func deferredHostInsertionKeepsItsExactResultUnlessSupersededOrCancelled(contender: Contender) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SettingsRoute.self))
            Branches {
                Branch("first") {}
                Branch("second") { testSheet(testDestination(CountingProbeRoute.self)) }
            }
        })
        engine.routeScopeDidInstallInView(engine.root)
        let branch = try #require(engine.root.branchScopes["second"])
        let recorder = ResolutionRecorder()
        let origin = RouteRequestOrigin(scope: engine.root)
        let first = Task { await engine.requestRouteWhenReady(CountingProbeRoute(name: "staged", recorder: recorder), origin: origin) }
        try await waitUntil { engine.pendingPresentation != nil && !engine.isNavigating }
        #expect(branch.path.isEmpty)
        #expect(engine.isPresentationRequestInProgress)
        if contender == .cancelled {
            let pending = try #require(engine.pendingPresentation)
            first.cancel()
            #expect(await first.value == nil)
            engine.routeScopeDidInstallInView(branch)
            engine.resumePendingPresentation(pending)
            #expect(branch.path.isEmpty)
        } else if contender == .accepted {
            let latest = await engine.requestRouteWhenReady(SettingsRoute(), origin: origin)
            #expect(await first.value == nil)
            #expect(latest === engine.tree.rootPath.last)
            engine.routeScopeDidInstallInView(branch)
            #expect(branch.path.isEmpty)
        } else {
            if contender == .dropped {
                #expect(await engine.requestRouteWhenReady(DroppedRoute(), origin: origin) == nil)
                #expect(engine.pendingPresentation?.route is CountingProbeRoute)
            }
            engine.routeScopeDidInstallInView(branch)
            #expect(await first.value === branch.path.last)
            #expect(branch.path.count == 1)
        }
        #expect(!engine.isPresentationRequestInProgress)
        #expect(engine.pendingRoute == nil)
    }

    enum Contender: Sendable {
        case dropped, unmapped, invalidSelection, cancelled, accepted, slow, none
    }

    private func fixture() -> RouterEngine {
        RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(SlowProbeRoute.self))
            testSheet(testDestination(SettingsRoute.self))
            testSheet(testDestination(CountingProbeRoute.self))
            testPush(testDestination(HomeDetailRoute.self))
        })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        try #require(condition())
    }
}

@MainActor
private final class ProbeResolutionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var started = false
    private(set) var resolutionCount = 0

    func wait() async {
        resolutionCount += 1
        started = true
        await withCheckedContinuation {
            continuation = $0
            startWaiter?.resume()
            startWaiter = nil
        }
    }

    func waitForStart() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private struct SlowProbeRoute: Route {
    let gate: ProbeResolutionGate
    let outcome: RouteResolution

    init(gate: ProbeResolutionGate, outcome: RouteResolution = .allow) {
        self.gate = gate
        self.outcome = outcome
    }

    func resolveRoute() async -> RouteResolution {
        await gate.wait()
        return outcome
    }
}

private struct SlowReroutingProbeRoute: Route {
    let gate: ProbeResolutionGate
    let next: ProbeResolutionGate
    func resolveRoute() async -> RouteResolution {
        await gate.wait()
        return .reroute(SlowProbeRoute(gate: next))
    }
}

private struct OtherProbeRoute: Route {
    let gate: ProbeResolutionGate
    func resolveRoute() async -> RouteResolution {
        await gate.wait()
        return .allow
    }
}

@MainActor private final class ResolutionRecorder {
    var names: [String] = []
    var contexts: [String] = []
}

private struct CountingProbeRoute: Route {
    let name: String
    let recorder: ResolutionRecorder
    func resolveRoute() async -> RouteResolution {
        recorder.names.append(name)
        recorder.contexts.append(ProbeTaskContext.name)
        return .allow
    }
}

private enum ProbeTaskContext {
    @TaskLocal static var name = "none"
}

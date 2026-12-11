import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite struct RoutingDiagnosticsTests {
    @Test func missingBranchReportsTheContainerThatWasSearched() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches { Branch("wallet") {} }
            testSheet(testDestination(SettingsRoute.self)) {
                Branches { Branch("local") {} }
            }
        })
        let root = Router(engine: engine, scope: engine.root)
        await root.present(SettingsRoute())
        let sheet = try #require(engine.tree.rootPath.last)
        let targeted = Router(engine: engine, scope: sheet).branch("wallet")
        let origin = try #require(targeted.origin)

        guard case let .missingBranch(event) = origin.resolve(in: engine.tree) else {
            Issue.record("Expected an unresolved branch address")
            return
        }
        #expect(event.renderedMessage == "[branch] ⊘ cannot target a String branch in SettingsRoute — no matching Branch declaration")
        #expect(event.privateBranchValue == AnyHashable("wallet"))
        #expect(await targeted.resetToRoot() == false)
        #expect(engine.tree.rootPath.last === sheet)

        #expect(await Router(engine: engine, scope: sheet).unwind(.current))
        if case .inactive = origin.resolve(in: engine.tree) {} else {
            Issue.record("Expected a retired container to become inactive")
        }
    }

    @Test func anAddressCapturedWithoutAContainerStaysInvalidAfterMapConfiguration() throws {
        let engine = RouterEngine()
        let root = Router(engine: engine, scope: engine.root)
        let targeted = root.branch("home")
        let origin = try #require(targeted.origin)
        engine.configureMap(RootRouteMap { Branches { Branch("home") {} } })

        guard case let .missingBranch(event) = origin.resolve(in: engine.tree) else {
            Issue.record("Expected the original address to have no container")
            return
        }
        #expect(event.renderedMessage == "[branch] ⊘ cannot target a String branch from the application root — no enclosing Branches group was captured")
        #expect(event.privateBranchValue == AnyHashable("home"))
    }

    @Test func missingBranchRoutingKeepsTheValueOutOfThePublicMessage() {
        let engine = RouterEngine()
        let event = DepartureWarningEvent.branchRoutingTargetMissing(
            branch: "private branch identifier", parent: engine.root)
        #expect(event.renderedMessage == "[branch] ⊘ .routing(_:) found no String branch in the application root, so content inherits its parent scope")
        #expect(event.privateBranchValue == AnyHashable("private branch identifier"))
    }

    @Test func waitingForBranchHostIdentifiesTheRouteAndKeepsTheBranchValuePrivate() {
        let engine = RouterEngine()
        let event = DepartureWarningEvent.branchPresentationWaitingForHost(
            routeType: SettingsRoute.self, branch: "private branch identifier", container: engine.root)
        #expect(event.renderedMessage ==
            "[branch] ⏳ still waiting to present SettingsRoute in a String branch in the application root. "
            + "Check that the branch content mounts with .routing(branchValue) and that its presentation host is available.")
        #expect(event.privateBranchValue == AnyHashable("private branch identifier"))
    }

    @Test(arguments: [false, true])
    func unmatchedTypedPayloadProducesAWarningEvenWithAPayloadFreeHandler(hasPayloadFreeHandler: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(SettingsRoute.self))
        })
        var calls = 0
        if hasPayloadFreeHandler {
            engine.root.installHookDeclarations(hookDeclarations: [
                UnwindHandler(SettingsRoute.self) { calls += 1 }.declaration
            ])
        }
        await engine.present(SettingsRoute())
        let source = try #require(engine.tree.rootPath.last)
        let payload = Optional<String>.none
        let preparation = engine.beginUnwindHandlerDelivery(for: source,
            payload: payload as Any, in: engine.root, removing: [source])
        #expect(preparation.delivery == nil)
        #expect(preparation.warning?.renderedMessage
            == "[unwind] ⊘ unwound SettingsRoute without delivering its Optional<String> payload — no matching UnwindHandler")

        #expect(await Router(engine: engine, scope: source).unwind(.current, payload: payload))
        #expect(engine.tree.rootPath.isEmpty)
        #expect(calls == 0)
    }

    @Test func aCapturedCurrentUnwindRejectsAPayloadAfterItsSourceLeaves() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(SettingsRoute.self))
        })
        await engine.present(SettingsRoute())
        let source = try #require(engine.tree.rootPath.last)
        let unwind = engine.unwindRouteAction(from: source)
        #expect(await unwind())
        #expect(!(await unwind(payload: "private result")))
        let warning = DepartureWarningEvent.unwindPayloadSourceRemoved(payloadType: String.self)
        #expect(warning.renderedMessage ==
            "[unwind] ⊘ could not deliver String unwind payload — the captured source left navigation")
    }

    @Test func payloadFreeAndConflictingHandlerLookupsUseTheirExistingDiagnostics() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(SettingsRoute.self))
        })
        await engine.present(SettingsRoute())
        let source = try #require(engine.tree.rootPath.last)
        let payloadFree = engine.beginUnwindHandlerDelivery(for: source,
            payload: nil, in: engine.root, removing: [source])
        #expect(payloadFree.warning == nil)

        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(SettingsRoute.self, expecting: String.self) { _ in }.declaration,
            UnwindHandler(SettingsRoute.self, expecting: String.self) { _ in }.declaration
        ])
        let conflicting = engine.beginUnwindHandlerDelivery(for: source,
            payload: "saved", in: engine.root, removing: [source])
        #expect(conflicting.delivery == nil)
        #expect(conflicting.warning == nil)
    }
}

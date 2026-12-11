import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite struct UnwindRouteTests {
    @Test func localAndAncestorActionsCaptureDifferentScopes() async throws {
        let (engine, parent, _, leaf) = try await flow()
        let local = engine.unwindRouteAction(from: leaf)
        let ancestor = engine.unwindRouteAction(from: leaf, selection: .routeType(SettingsRoute.self))
        #expect(local == UnwindRouteAction(router: engine, routeScope: leaf))
        #expect(ancestor == UnwindRouteAction(router: engine, routeScope: parent))
        #expect(local != ancestor)
        #expect(await ancestor())
        #expect(engine.tree.rootPath.isEmpty)
        #expect(!(await local()))
    }

    @Test func nearestRepeatedTypeWinsAndIncludesCurrentScope() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Sheet(NumberedRoute.self) {
                Push(NumberedRoute.self) { Sheet(HomeDetailRoute.self) }
            }
        } destinations: {
            testDestination(NumberedRoute.self)
            testDestination(HomeDetailRoute.self)
        })
        await engine.present(NumberedRoute(number: 1))
        let outer = try #require(engine.tree.rootPath.last)
        await Router(engine: engine, scope: outer).present(NumberedRoute(number: 2))
        let inner = try #require(engine.tree.rootPath.last)
        #expect(engine.unwindRouteAction(from: inner, selection: .routeType(NumberedRoute.self))
            == UnwindRouteAction(router: engine, routeScope: inner))
        await Router(engine: engine, scope: inner).present(HomeDetailRoute())
        let leaf = try #require(engine.tree.rootPath.last)
        let action = engine.unwindRouteAction(from: leaf, selection: .routeType(NumberedRoute.self))
        #expect(action == UnwindRouteAction(router: engine, routeScope: inner))
        #expect(await action())
        #expect(engine.tree.rootPath.last === outer)
    }

    @Test func missingAndRemovedReadersNeverFallBack() async throws {
        let (engine, parent, _, leaf) = try await flow()
        let missing = engine.unwindRouteAction(from: leaf, selection: .routeType(MessageRoute.self))
        #expect(!(await missing()))
        #expect(!(await missing(payload: "ignored")))
        #expect(engine.tree.rootPath.last === leaf)
        #expect(!(await engine.unwindRouteAction(from: nil)()))
        #expect(await UnwindRouteAction(router: engine, routeScope: leaf)())
        let removed = engine.unwindRouteAction(from: leaf, selection: .routeType(SettingsRoute.self))
        #expect(!(await removed()))
        #expect(engine.tree.rootPath.scopes.contains { $0 === parent })
    }

    @Test func retainedAncestorActionNeverRetargetsAReplacementInstance() async throws {
        let (engine, parent, _, leaf) = try await flow()
        let action = engine.unwindRouteAction(from: leaf, selection: .routeType(SettingsRoute.self))
        #expect(await action())
        await engine.present(SettingsRoute())
        let replacement = try #require(engine.tree.rootPath.last)
        #expect(replacement !== parent)
        #expect(!(await action()))
        #expect(engine.tree.rootPath.last === replacement)
    }

    @Test func lookupNeverSearchesASiblingBranch() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch("first") { Push(SettingsRoute.self) }
                Branch("second") { Push(HomeDetailRoute.self) }
            }
        } destinations: {
            testDestination(SettingsRoute.self)
            testDestination(HomeDetailRoute.self)
        })
        await Router(engine: engine, scope: engine.root).branch("first").present(SettingsRoute())
        await Router(engine: engine, scope: engine.root).branch("second").present(HomeDetailRoute())
        let first = try #require(engine.root.branchScopes["first"]?.path.last)
        let second = try #require(engine.root.branchScopes["second"]?.path.last)
        #expect(!(await engine.unwindRouteAction(from: second, selection: .routeType(SettingsRoute.self))()))
        #expect(engine.root.branchScopes["first"]?.path.last === first)
        #expect(engine.root.branchScopes["second"]?.path.last === second)
    }

    @Test func ancestorActionPreservesTypedPayloadDelivery() async throws {
        let (engine, _, _, leaf) = try await flow()
        var received: String?
        engine.root.installHookDeclarations(sourceID: "receiver", hookDeclarations: [
            UnwindHandler(SettingsRoute.self, expecting: String.self) { received = $0 }.declaration
        ])
        let action = engine.unwindRouteAction(from: leaf, selection: .routeType(SettingsRoute.self))
        #expect(await action(payload: "completed"))
        #expect(received == "completed")
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test func missingTargetWarningIdentifiesRequestedType() {
        let event = DepartureWarningEvent.unwindRouteTargetMissing(target: .routeType(SettingsRoute.self))
        #expect(event.renderedMessage == "[unwind] ⊘ could not find a live SettingsRoute from the source scope")
    }

    @Test(arguments: [false, true])
    func policiesMatchBetweenRouterAndReader(useReader: Bool) async throws {
        let cases: [(Router.UnwindTarget, Int, String)] = [
            (.current, 3, "message"), (.nearestModal, 2, "numbered")
        ]
        for (policy, remaining, expectedSource) in cases {
            let (engine, leaf) = try await policyFlow()
            var received: String?
            engine.root.installHookDeclarations(sourceID: "receiver", hookDeclarations: [
                UnwindHandler(MessageRoute.self, expecting: String.self) { received = "message:\($0)" }.declaration,
                UnwindHandler(NumberedRoute.self, expecting: String.self) { received = "numbered:\($0)" }.declaration
            ])
            // The public reader and router accept the very same policy value.
            _ = UnwindRoute(policy)
            let accepted: Bool
            if useReader {
                accepted = await engine.unwindRouteAction(from: leaf, target: policy)(payload: "done")
            } else {
                accepted = await Router(engine: engine, scope: leaf).unwind(policy, payload: "done")
            }
            #expect(accepted, "policy: \(policy), reader: \(useReader)")
            #expect(engine.root.branchScopes["flow"]?.path.count == remaining)
            #expect(engine.root.branchScopes["other"]?.path.count == 1)
            #expect(received == "\(expectedSource):done")
        }
    }

    @Test(arguments: [false, true])
    func currentAtCapturedBranchRootPreservesPushes(useReader: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("home") {
                    testPush(testDestination(HomeDetailRoute.self)) {
                        testPush(testDestination(SettingsRoute.self))
                    }
                }
            }
        })
        let branch = try #require(engine.root.branchScopes["home"])
        let scoped = Router(engine: engine, scope: branch)
        let action = engine.unwindRouteAction(from: branch)
        await scoped.present(HomeDetailRoute())
        let detail = try #require(branch.path.last)
        await Router(engine: engine, scope: detail).present(SettingsRoute())
        let settings = try #require(branch.path.last)
        #expect(branch.path.count == 2)

        let accepted = if useReader { await action() } else { await scoped.unwind(.current) }
        #expect(!accepted)
        #expect(branch.path.scopes.elementsEqual([detail, settings], by: { $0 === $1 }))

        let targeted = Router(engine: engine, scope: engine.root).branch("home")
        #expect(await targeted.unwind(.current))
        #expect(branch.path.count == 1)
        #expect(branch.path.last === detail)
    }

    @Test(arguments: [false, true])
    func columnRootRequiresExplicitModalPolicyToCloseItsSheet(useReader: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            testSheet(testDestination(LoginRoute.self)) {
                Branches(concurrent: true) {
                    Branch("sidebar") { testPush(testDestination(HomeDetailRoute.self)) }
                    Branch("detail") { testPush(testDestination(TransactionRoute.self)) }
                }
            }
        })
        let root = Router(engine: engine, scope: engine.root)
        await root.present(LoginRoute())
        let modal = try #require(engine.tree.rootPath.last)
        let sidebar = try #require(modal.branchScopes["sidebar"])
        let detail = try #require(modal.branchScopes["detail"])
        let scoped = Router(engine: engine, scope: sidebar)
        await scoped.present(HomeDetailRoute())
        await Router(engine: engine, scope: detail).present(TransactionRoute())
        let sidebarPush = try #require(sidebar.path.last)
        let detailPush = try #require(detail.path.last)

        let rootAccepted = if useReader {
            await engine.unwindRouteAction(from: engine.root)()
        } else {
            await root.unwind(.current)
        }
        let columnAccepted = if useReader {
            await engine.unwindRouteAction(from: sidebar)()
        } else {
            await scoped.unwind(.current)
        }
        #expect(!rootAccepted)
        #expect(!columnAccepted)
        #expect(engine.root.lane.modal === modal)
        #expect(sidebar.path.last === sidebarPush)
        #expect(detail.path.last === detailPush)

        let dismissed = if useReader {
            await engine.unwindRouteAction(from: sidebar, target: .nearestModal)()
        } else {
            await scoped.unwind(.nearestModal)
        }
        #expect(dismissed)
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test(arguments: [false, true])
    func routeTypeOverloadDismissesMatchedFlow(usePayload: Bool) async throws {
        let (engine, _, _, leaf) = try await flow()
        var received: String?
        engine.root.installHookDeclarations(sourceID: "receiver", hookDeclarations: [
            UnwindHandler(SettingsRoute.self, expecting: String.self) { received = $0 }.declaration
        ])
        let router = Router(engine: engine, scope: leaf)
        if usePayload {
            #expect(await router.unwind(from: SettingsRoute.self, payload: "done"))
            #expect(received == "done")
        } else {
            #expect(await router.unwind(from: SettingsRoute.self))
            #expect(received == nil)
        }
        #expect(engine.tree.rootPath.isEmpty)
        #expect(!(await router.unwind(from: SettingsRoute.self)))
    }

    @Test func capturedModalIncludesLaterPushesAndDoesNotRetargetAReplacement() async throws {
        let (engine, leaf) = try await policyFlow()
        let modal = try #require(engine.root.branchScopes["flow"]?.path.scopes.dropLast().last)
        let action = engine.unwindRouteAction(from: modal, target: .nearestModal)
        #expect(await engine.unwindRouteAction(from: leaf)())
        await Router(engine: engine, scope: modal).present(MessageRoute())
        #expect(await action())
        #expect(engine.root.branchScopes["flow"]?.path.count == 2)
        #expect(!(await engine.unwindRouteAction(from: leaf)()))
        let child = try #require(engine.root.branchScopes["flow"]?.path.last)
        await Router(engine: engine, scope: child).present(NumberedRoute(number: 2))
        let replacement = try #require(engine.root.branchScopes["flow"]?.path.last)
        await Router(engine: engine, scope: replacement).present(MessageRoute())
        #expect(!(await action()))
        #expect(engine.root.branchScopes["flow"]?.path.count == 4)
    }

    @Test func rootResetRequiresItsOriginalRequester() async throws {
        let (engine, _, _, leaf) = try await flow()
        let router = Router(engine: engine, scope: leaf)
        #expect(await engine.unwindRouteAction(from: leaf)())
        #expect(!(await router.resetToRoot()))
        #expect(engine.tree.rootPath.count == 2)
    }

    @Test func missingModalNeverFallsBackToLocalDismissal() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Push(SettingsRoute.self)
        } destinations: { testDestination(SettingsRoute.self) })
        await engine.present(SettingsRoute())
        let scope = try #require(engine.tree.rootPath.last)
        #expect(!(await Router(engine: engine, scope: scope).unwind(.nearestModal)))
        #expect(!(await engine.unwindRouteAction(from: scope, target: .nearestModal)()))
        #expect(engine.tree.rootPath.last === scope)
        #expect(!(await Router(engine: engine, scope: scope).unwind(from: NumberedRoute.self)))
    }

    private func policyFlow() async throws -> (RouterEngine, RouteScope) {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches(concurrent: true) {
                Branch("flow") {
                    Sheet(SettingsRoute.self) {
                        Push(HomeDetailRoute.self) {
                            Sheet(NumberedRoute.self) { Push(MessageRoute.self) }
                        }
                    }
                }
                Branch("other") { Push(HomeDetailRoute.self) }
            }
        } destinations: {
            testDestination(SettingsRoute.self)
            testDestination(HomeDetailRoute.self)
            testDestination(NumberedRoute.self)
            testDestination(MessageRoute.self)
        })
        await Router(engine: engine, scope: engine.root).branch("other").present(HomeDetailRoute())
        await Router(engine: engine, scope: engine.root).branch("flow").present(SettingsRoute())
        let branch = try #require(engine.root.branchScopes["flow"])
        var current = try #require(branch.path.last)
        await Router(engine: engine, scope: current).present(HomeDetailRoute())
        current = try #require(branch.path.last)
        await Router(engine: engine, scope: current).present(NumberedRoute(number: 1))
        current = try #require(branch.path.last)
        await Router(engine: engine, scope: current).present(MessageRoute())
        return (engine, try #require(branch.path.last))
    }

    private func flow() async throws -> (RouterEngine, RouteScope, RouteScope, RouteScope) {
        let engine = RouterEngine(routes: RootRouteMap {
            Sheet(SettingsRoute.self) { Push(HomeDetailRoute.self) { Sheet(NumberedRoute.self) } }
        } destinations: {
            testDestination(SettingsRoute.self)
            testDestination(HomeDetailRoute.self)
            testDestination(NumberedRoute.self)
        })
        await engine.present(SettingsRoute())
        let parent = try #require(engine.tree.rootPath.last)
        await Router(engine: engine, scope: parent).present(HomeDetailRoute())
        let child = try #require(engine.tree.rootPath.last)
        await Router(engine: engine, scope: child).present(NumberedRoute(number: 1))
        return (engine, parent, child, try #require(engine.tree.rootPath.last))
    }
}

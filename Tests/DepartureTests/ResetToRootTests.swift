import SwiftUI
import Testing
@testable import Departure

@MainActor @Suite(.timeLimit(.minutes(1))) struct ResetToRootTests {


    @Test(arguments: [false, true])
    func optionalNilRemainsATypedPayloadForResetAndCapturedDismissal(useReset: Bool) async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Push(SettingsRoute.self)
        } destinations: { testDestination(SettingsRoute.self) })
        var payloads: [String?] = []
        var payloadFreeCalls = 0
        engine.root.installHookDeclarations(sourceID: "receiver", hookDeclarations: [
            UnwindHandler(SettingsRoute.self, expecting: Optional<String>.self) { payloads.append($0) }.declaration,
            UnwindHandler(SettingsRoute.self) { payloadFreeCalls += 1 }.declaration
        ])
        await engine.present(SettingsRoute())
        let source = try #require(engine.tree.rootPath.last)
        if useReset {
            #expect(await Router(engine: engine, scope: source).resetToRoot(payload: Optional<String>.none))
        } else {
            #expect(await engine.unwindRouteAction(from: source)(payload: Optional<String>.none))
        }
        try #require(payloads.count == 1)
        #expect(payloads[0] == nil)
        #expect(payloadFreeCalls == 0)
        #expect(engine.tree.rootPath.isEmpty)
    }

    @Test func resetFromAnInactivePushNotifiesOnlyWhenThatPushIsLaterUnwound() async throws {
        let engine = RouterEngine(routes: RootRouteMap {
            Branches {
                Branch("home") { testPush(testDestination(HomeDetailRoute.self)) }
                Branch("wallet") { testPush(testDestination(SettingsRoute.self)) }
            }
        })
        var payloads: [String] = []
        engine.root.installHookDeclarations(hookDeclarations: [
            UnwindHandler(HomeDetailRoute.self, expecting: String.self) { payloads.append($0) }.declaration
        ])
        let root = Router(engine: engine, scope: engine.root)
        await root.branch("home").present(HomeDetailRoute())
        let homePush = try #require(engine.root.branchScopes["home"]?.path.last)
        await root.branch("wallet").present(SettingsRoute())
        let walletPush = try #require(engine.root.branchScopes["wallet"]?.path.last)
        let scoped = Router(engine: engine, scope: homePush)
        #expect(await scoped.resetToRoot(payload: "reset"))
        #expect(homePush.belongs(to: engine.tree))
        #expect(!walletPush.belongs(to: engine.tree))
        #expect(payloads.isEmpty)

        #expect(await scoped.unwind(.current, payload: "saved"))
        #expect(!homePush.belongs(to: engine.tree))
        #expect(payloads == ["saved"])
    }

    #if DEBUG
    @Test func logIdentifiesResetRatherThanADismissalTarget() {
        let event = DepartureLogEvent.resetToRootRequested
        #expect(event.logLevel == .normal)
        #expect(event.renderedMessage == "[unwind] ⇢ requested reset to application root")
    }
    #endif
}

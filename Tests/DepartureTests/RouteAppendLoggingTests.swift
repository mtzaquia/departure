//
//  Copyright (c) 2026 @mtzaquia
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import SwiftUI
import Testing
@testable import Departure

#if DEBUG
@MainActor @Suite struct RouteAppendLoggingTests {
    @Test func hostlessGlobalDiagnosticIdentifiesTheRouteType() {
        let event = DepartureLogEvent.globalRouteWithoutPresentationHost(routeType: SettingsRoute.self)
        #expect(event.logLevel == .normal)
        #expect(event.message == "no mounted presentation host for global SettingsRoute in foreground ancestry")
    }

    @Test func missingStackHostExplainsTheRequiredPlacement() {
        #expect(DepartureWarningEvent.pushHostOutsideNavigationStack.renderedMessage ==
            "[route] ⊘ cannot push from an automatic routing host outside a NavigationStack. "
                + "Add `.routing()` to the content inside your NavigationStack, "
                + "for example: `NavigationStack { Root().routing() }`.")
    }
    @Test(arguments: [RoutePresentation.Style.sheet, .cover(.slide), .cover(.fade)], [false, true])
    func modalPushExplainsItsSelectedHostAndConditionalFix(ownerStyle: RoutePresentation.Style, explicit: Bool) async throws {
        let (engine, owner, match) = try await context(ownerStyle: ownerStyle)
        owner.setRoutingHost(.automatic, for: RouteScopeAttachment.ID())
        if explicit {
            owner.setRoutingHost(.explicit, for: RouteScopeAttachment.ID())
        }
        let route = HomeDetailRoute()
        await Router(engine: engine, scope: owner).present(route)
        let appended = try #require(engine.tree.rootPath.last)
        #expect(appended.route is HomeDetailRoute)
        #expect(!appended.lifecycle.isInstalled)

        let path = engine.tree.rootPath.departureDebugPathDescription
        let event = DepartureLogEvent.routeAppended(route: route, path: path, match: match)
        let host = explicit ? "explicit" : "automatic"
        var expected = "[route][r:12345678] ✓ appended \(route.departureDebugDescription) to path"
            + " | style=push owner=SettingsRoute host=\(host)\n  path: \(path)"
        if !explicit {
            expected += "\n  hint: SettingsRoute has no explicit routing host."
                + " If its RouteDestination creates a NavigationStack, add `.routing()`"
                + " to the root content inside that stack."
        }
        let rendered = DepartureLogTrace.$id.withValue("r:12345678") { event.renderedMessage }
        #expect(event.logLevel == .normal)
        #expect(rendered == expected)
    }

    @Test(arguments: [RoutePresentation.Style.push, .replace])
    func automaticNonModalOwnersDoNotSuggestAMissingModalHost(ownerStyle: RoutePresentation.Style) async throws {
        let (_, owner, match) = try await context(ownerStyle: ownerStyle)
        owner.setRoutingHost(.automatic, for: RouteScopeAttachment.ID())
        let message = DepartureLogEvent.routeAppended(route: HomeDetailRoute(), path: "path", match: match).message
        #expect(message.contains("style=push owner=SettingsRoute host=automatic"))
        #expect(!message.contains("hint:"))
    }

    @Test(arguments: [RoutePresentation.Style.sheet, .cover(.slide), .cover(.fade), .replace])
    func nonPushAppendsDoNotSuggestAMissingStack(childStyle: RoutePresentation.Style) async throws {
        let (_, owner, match) = try await context(ownerStyle: .sheet, childStyle: childStyle)
        owner.setRoutingHost(.automatic, for: RouteScopeAttachment.ID())
        let message = DepartureLogEvent.routeAppended(route: HomeDetailRoute(), path: "path", match: match).message
        #expect(message.contains("owner=SettingsRoute host=automatic"))
        #expect(!message.contains("hint:"))
    }

    @Test func automaticRootPushDoesNotSuggestAMissingModalHost() throws {
        let engine = RouterEngine(routes: RootRouteMap { testPush(testDestination(HomeDetailRoute.self)) })
        engine.root.setRoutingHost(.automatic, for: RouteScopeAttachment.ID())
        let match = try #require(engine.tree.resolvePresentation(of: HomeDetailRoute())?.declaration)
        let event = DepartureLogEvent.routeAppended(route: HomeDetailRoute(), path: "path", match: match)
        #expect(event.message.contains("style=push owner=root host=automatic"))
        #expect(!event.message.contains("hint:"))
    }

    @Test func hostDiagnosticsFollowSelectionConflictsAndRemoval() async throws {
        let (_, owner, match) = try await context(ownerStyle: .sheet)
        let automatic = RouteScopeAttachment.ID(), first = RouteScopeAttachment.ID(), second = RouteScopeAttachment.ID()
        let event = DepartureLogEvent.routeAppended(route: HomeDetailRoute(), path: "path", match: match)
        #expect(event.message.contains("host=missing"))
        #expect(!event.message.contains("hint:"))
        owner.setRoutingHost(.automatic, for: automatic)
        #expect(event.message.contains("host=automatic"))
        #expect(event.message.contains("hint:"))
        owner.setRoutingHost(.explicit, for: first)
        #expect(event.message.contains("host=explicit"))
        #expect(!event.message.contains("hint:"))
        owner.setRoutingHost(.explicit, for: second)
        #expect(owner.presentationHost == .conflict)
        #expect(event.message.contains("host=conflict"))
        #expect(!event.message.contains("hint:"))
        owner.setRoutingHost(nil, for: second)
        #expect(event.message.contains("host=explicit"))
        owner.setRoutingHost(nil, for: first)
        #expect(event.message.contains("host=automatic"))
        #expect(event.message.contains("hint:"))
        owner.setRoutingHost(nil, for: automatic)
        #expect(event.message.contains("host=missing"))
        #expect(!event.message.contains("hint:"))
    }

    private func context(ownerStyle: RoutePresentation.Style, childStyle: RoutePresentation.Style = .push) async throws
        -> (RouterEngine, RouteScope, RouterEngine.ResolvedRouteTarget) {
        let engine = RouterEngine(routes: RootRouteMap {
            AnyRouteDeclaration(SettingsRoute.self, presentation: .init(style: ownerStyle), children: [
                RouteScopeDeclaration(routes: [
                    AnyRouteDeclaration(HomeDetailRoute.self, presentation: .init(style: childStyle))
                ])
            ])
        } destinations: {
            testDestination(SettingsRoute.self)
            testDestination(HomeDetailRoute.self)
        })
        await engine.present(SettingsRoute())
        let owner = try #require(engine.tree.rootPath.last)
        let match = try #require(engine.tree.resolvePresentation(of: HomeDetailRoute(), from: owner)?.declaration)
        return (engine, owner, match)
    }
}
#endif

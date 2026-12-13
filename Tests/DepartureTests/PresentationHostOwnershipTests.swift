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

@MainActor @Suite struct PresentationHostOwnershipTests {
    @Test func replacingAnAnchorInvalidatesAvailabilityWithoutReinstalling() {
        let lifecycle = RouteLifecycle()
        let first = UUID(), replacement = UUID()
        #expect(lifecycle.attach(nil, id: first))
        let installation = HostChanges(), availability = HostChanges()
        withObservationTracking {
            #expect(lifecycle.isInstalled)
        } onChange: {
            MainActor.assumeIsolated { installation.count += 1 }
        }
        withObservationTracking {
            #expect(lifecycle.isAvailable)
        } onChange: {
            MainActor.assumeIsolated { availability.count += 1 }
        }

        #expect(!lifecycle.attach(PlatformView(), id: replacement))
        #expect(!lifecycle.detach(id: first))
        #expect(lifecycle.isInstalled && !lifecycle.isAvailable)
        #expect(installation.count == 0)
        #expect(availability.count == 1)
        #expect(lifecycle.detach(id: replacement))
        #expect(installation.count == 1)
    }

    @Test func onlyTheWinningRegistrationInvalidatesPresentation() {
        let scope = RouteScope(id: "root", route: nil)
        let owner = RouteScopeAttachment.ID(), fallback = RouteScopeAttachment.ID()
        scope.setRoutingHost(.branch(AnyRouteBranchSelection(Binding.constant(1))), for: owner)
        let changes = HostChanges()
        withObservationTracking {
            #expect(scope.presentationHostID == owner)
        } onChange: {
            MainActor.assumeIsolated { changes.count += 1 }
        }

        scope.setRoutingHost(.branch(AnyRouteBranchSelection(Binding.constant(2))), for: owner)
        scope.setRoutingHost(.automatic, for: fallback)
        #expect(scope.branchSelection?.value() == AnyHashable(2))
        #expect(changes.count == 0)
        scope.setRoutingHost(nil, for: owner)
        #expect(changes.count == 1)
        #expect(scope.presentationHostID == fallback)
        #expect(scope.branchSelection == nil)
    }

    @Test func changingHostRoleRefreshesPushReadinessEvenWithTheSameID() {
        let scope = RouterEngine(routes: RootRouteMap { testPush(testDestination(NumberedRoute.self)) }).root
        let id = RouteScopeAttachment.ID()
        scope.setRoutingHost(.automatic, for: id)
        let changes = HostChanges()
        withObservationTracking {
            #expect(scope.presentationStyles(hostedBy: id, automaticPushIsReady: false).isEmpty)
        } onChange: {
            MainActor.assumeIsolated { changes.count += 1 }
        }
        scope.setRoutingHost(.explicit, for: id)
        #expect(changes.count == 1)
        #expect(scope.presentationStyles(hostedBy: id, automaticPushIsReady: false) == [.push])
    }

    @MainActor private final class HostChanges { var count = 0 }

    @Test func automaticPushWaitsForStackPlacementWithoutDisablingOtherStyles() {
        let engine = RouterEngine(routes: RootRouteMap {
            testPush(testDestination(NumberedRoute.self))
            testSheet(testDestination(SettingsRoute.self))
        })
        let host = RouteScopeAttachment.ID()
        engine.root.setRoutingHost(.automatic, for: host)
        #expect(engine.root.presentationStyles(hostedBy: host, automaticPushIsReady: false) == [.sheet])
        #expect(engine.root.presentationStyles(hostedBy: host, automaticPushIsReady: true) == [.push, .sheet])
        #expect(engine.root.presentationHostID == host)
    }

    @Test func explicitHostDoesNotWaitForAutomaticStackPlacement() {
        let engine = RouterEngine(routes: RootRouteMap { testPush(testDestination(NumberedRoute.self)) })
        let automatic = RouteScopeAttachment.ID(), explicit = RouteScopeAttachment.ID()
        let scope = engine.root
        scope.setRoutingHost(.automatic, for: automatic)
        scope.setRoutingHost(.explicit, for: explicit)
        #expect(scope.presentationStyles(hostedBy: explicit, automaticPushIsReady: false) == [.push])
        #expect(scope.presentationStyles(hostedBy: automatic, automaticPushIsReady: true).isEmpty)
        scope.setRoutingHost(nil, for: explicit)
        #expect(scope.presentationStyles(hostedBy: automatic, automaticPushIsReady: true) == [.push])
        #expect(scope.presentationStyles(hostedBy: automatic, automaticPushIsReady: false).isEmpty)
    }

    @Test func pendingPushSurvivesHostHandoverAndStaleNilWriteBack() async throws {
        let engine = RouterEngine(routes: RootRouteMap { testPush(testDestination(NumberedRoute.self)) })
        let automatic = RouteScopeAttachment.ID(), explicit = RouteScopeAttachment.ID()
        let scope = engine.root
        scope.setRoutingHost(.automatic, for: automatic)
        await engine.present(NumberedRoute(number: 1))
        let pushed = try #require(engine.tree.rootPath.last)
        engine.routeScopeDidInstallInView(pushed)
        let old = engine.routePresentationBinding(from: scope, matching: .push, hostedBy: automatic)
        scope.setRoutingHost(.explicit, for: explicit)
        old.wrappedValue = nil
        #expect(engine.tree.rootPath.last === pushed)
        let explicitBinding = engine.routePresentationBinding(from: scope, matching: .push, hostedBy: explicit)
        #expect(explicitBinding.wrappedValue?.scope === pushed)
        scope.setRoutingHost(nil, for: explicit)
        explicitBinding.wrappedValue = nil
        #expect(engine.tree.rootPath.last === pushed)
        #expect(engine.routePresentationBinding(from: scope, matching: .push, hostedBy: automatic).wrappedValue?.scope === pushed)
    }

    @Test(arguments: [false, true])
    func duplicateExplicitHostsDisablePresentationUntilOneRemains(removeFirst: Bool) async {
        let engine = RouterEngine(routes: RootRouteMap { testSheet(testDestination(SettingsRoute.self)) })
        let first = RouteScopeAttachment.ID(), second = RouteScopeAttachment.ID(), automatic = RouteScopeAttachment.ID()
        let scope = engine.root
        scope.setRoutingHost(.automatic, for: automatic)
        scope.setRoutingHost(.explicit, for: first)
        scope.setRoutingHost(.explicit, for: second)
        #expect(scope.hasConflictingPresentationHosts)
        #expect(scope.presentationHostID == nil)
        await engine.present(SettingsRoute())
        #expect(engine.tree.rootPath.isEmpty)
        #expect(engine.routePresentationBinding(from: scope, matching: .sheet).wrappedValue == nil)
        scope.setRoutingHost(nil, for: removeFirst ? first : second)
        #expect(!scope.hasConflictingPresentationHosts)
        #expect(scope.presentationHostID == (removeFirst ? second : first))
        await engine.present(SettingsRoute())
        #expect(engine.routePresentationBinding(from: scope, matching: .sheet, hostedBy: scope.presentationHostID).wrappedValue?.scope === engine.tree.rootPath.last)
    }

    @Test func ambiguousAutomaticHostsRequireAnExplicitOwner() {
        let scope = RouteScope(id: "root", route: nil)
        let first = RouteScopeAttachment.ID(), second = RouteScopeAttachment.ID(), explicit = RouteScopeAttachment.ID()
        scope.setRoutingHost(.automatic, for: first)
        scope.setRoutingHost(.automatic, for: second)
        #expect(scope.hasConflictingPresentationHosts)
        #expect(scope.presentationHostID == nil)
        scope.setRoutingHost(.explicit, for: explicit)
        #expect(!scope.hasConflictingPresentationHosts)
        #expect(scope.presentationHostID == explicit)
        scope.setRoutingHost(nil, for: explicit)
        #expect(scope.hasConflictingPresentationHosts)
    }
    @Test func explicitPhysicalHostWinsAndRestoresAutomaticHost() {
        let scope = RouteScope(id: "root", route: nil)
        let automatic = RouteScopeAttachment.ID(), explicit = RouteScopeAttachment.ID()
        scope.setRoutingHost(.explicit, for: explicit)
        scope.setRoutingHost(.automatic, for: automatic)
        #expect(scope.presentationHostID == explicit)
        scope.setRoutingHost(nil, for: explicit)
        #expect(scope.presentationHostID == automatic)
        scope.setRoutingHost(nil, for: automatic)
        #expect(scope.presentationHostID == nil)
    }

    @Test(arguments: [RoutePresentation.Style.push, .sheet, .cover(.slide), .cover(.fade), .replace])
    func bindingWriteBackIsAcceptedOnlyFromOwningHost(style: RoutePresentation.Style) async throws {
        let destination = testDestination(NumberedRoute.self)
        let engine = RouterEngine(routes: RootRouteMap {
            testDeclaration(destination, presentation: .init(style: style))
        })
        let owner = RouteScopeAttachment.ID(), stranger = RouteScopeAttachment.ID()
        engine.root.setRoutingHost(.explicit, for: owner)
        await engine.present(NumberedRoute(number: 1))
        let scope = try #require(engine.tree.rootPath.last)
        // An unseen iOS 17 push rejects nil intentionally. Model an actual
        // destination that has appeared and is now leaving its native host.
        engine.routeScopeDidInstallInView(scope)
        engine.routeScopeDidLeaveView(scope)
        let foreign = engine.routePresentationBinding(from: engine.root, matching: style, hostedBy: stranger)
        #expect(foreign.wrappedValue == nil)
        foreign.wrappedValue = nil
        #expect(engine.tree.rootPath.last === scope)
        let binding = engine.routePresentationBinding(from: engine.root, matching: style, hostedBy: owner)
        #expect(binding.wrappedValue?.scope === scope)
        binding.wrappedValue = nil
        #expect(engine.tree.rootPath.isEmpty)
    }
    @Test func staleDefaultDismissalCannotClearReplacement() async throws {
        let engine = RouterEngine(routes: RootRouteMap { testSheet(testDestination(NumberedRoute.self)) })
        await engine.present(NumberedRoute(number: 1))
        let oldBinding = engine.routePresentationBinding(from: engine.root, matching: .sheet)
        await engine.present(NumberedRoute(number: 2))
        let replacement = try #require(engine.tree.rootPath.last)
        oldBinding.wrappedValue = nil
        #expect(engine.tree.rootPath.last === replacement)
    }

    @Test func branchDeclarationsUseTheBranchBindingHost() async throws {
        let engine = RouterEngine(routes: RootRouteMap { Branches { Branch(AppTab.home) {
            testSheet(testDestination(SettingsRoute.self))
        } } })
        let branch = try #require(engine.root.branchScopes[AppTab.home])
        let host = RouteScopeAttachment.ID()
        branch.setRoutingHost(.explicit, for: host)
        await Router(engine: engine, scope: branch).present(SettingsRoute())
        let scope = try #require(branch.path.last)
        #expect(engine.routePresentationBinding(from: branch, matching: .sheet, hostedBy: host).wrappedValue?.scope === scope)
        #expect(engine.routePresentationBinding(from: engine.root, matching: .sheet).wrappedValue == nil)
    }
}

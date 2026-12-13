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

import Observation
import SwiftUI
import Testing
@testable import Departure

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReplaceTests {


    @Test(arguments: [true, false], [true, false])
    func selectionActivatesAndCompletesWithALazyHost(concurrent: Bool, explicit: Bool) async {
        let fixture = ReplaceFixture(concurrent: concurrent)
        let source = explicit ? fixture.router.branch("wallet") : fixture.local(fixture.sidebar)
        await source.present(SelectedRoute(number: 1))
        #expect(fixture.selection.value == "wallet")
        #expect(fixture.engine.pendingRoute == nil)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 1))
        #expect(fixture.engine.tree.rootPath.isEmpty)
        fixture.mountWallet()
        fixture.engine.resumePendingRoute(for: "wallet", in: fixture.engine.root)
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 1))
        #expect(fixture.engine.pendingRoute == nil)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .replace) != nil)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .push) == nil)
    }

    @Test func replacementClearsDescendantsAndPreservesAnotherColumn() async throws {
        let fixture = ReplaceFixture()
        await fixture.local(fixture.sidebar).present(SiblingRoute())
        let sibling = try #require(fixture.sidebar.path.first)
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let previous = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: previous)
        await fixture.local(previous).present(ChildRoute())
        await fixture.local(previous).present(OverlayRoute())
        #expect(fixture.wallet.path.count == 3)
        await fixture.router.branch("wallet").present(SelectedRoute(number: 2))
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 2))
        #expect(fixture.sidebar.path.first === sibling)
        #expect(fixture.engine.tree.currentModalScope == nil)
        #expect(fixture.engine.routePhase(for: sibling) == .active)
        #expect(await fixture.local(previous).resetToRoot() == false)
    }

    @Test func equivalentSelectionKeepsIdentityAndClearsItsChildPath() async throws {
        let fixture = ReplaceFixture()
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first === selected)
    }

    @Test func equalPushedRouteDoesNotSubstituteForTheSelectedSlot() async throws {
        let fixture = ReplaceFixture()
        let pushed = RouteScope(id: "pushed-equal", route: SelectedRoute(number: 1))
        pushed.attachPresentation(to: fixture.wallet,
            declaration: testDeclaration(testDestination(SelectedRoute.self), presentation: .init(style: .push))._routeDeclarations[0])
        fixture.engine.mutateRouteGraph { fixture.wallet.path.append(pushed) }
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        #expect(selected !== pushed)
        #expect(selected.presentationDeclaration?.presentationKind == .replace)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .push) == nil)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .replace)?.scope === selected)
    }

    @Test func equalSelectionSurvivesNativeBindingHostReplacement() async throws {
        let fixture = ReplaceFixture()
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let old = try #require(fixture.wallet.path.first)
        let newHostID = RoutePresentationHostID()
        fixture.engine.mutateRouteGraph {
            fixture.engine.root.attachTestBranch(fixture.wallet, for: "wallet",
                presentationHostID: newHostID)
        }
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        #expect(selected === old)
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .replace,
            hostedBy: newHostID)?.scope === selected)
    }

    @Test func childUnwindRetainsSelectionAndSelectionUnwindRestoresPlaceholder() async throws {
        let fixture = ReplaceFixture()
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        let child = try #require(fixture.wallet.path.last)
        #expect(await fixture.local(child).unwind(.current))
        #expect(fixture.wallet.path.first === selected)
        #expect(await fixture.local(selected).unwind(.current))
        #expect(fixture.wallet.path.isEmpty)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .replace) == nil)
    }

    @Test func replacementWaitsForInstalledSelectionAndLatestRequestWins() async throws {
        let fixture = ReplaceFixture()
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let old = try #require(fixture.wallet.path.first)
        old.attachHost(nil, id: UUID())
        let first = Task { await fixture.router.branch("wallet").present(SelectedRoute(number: 2)) }
        while fixture.engine.pendingRoute == nil { await Task.yield() }
        #expect(fixture.wallet.path.isEmpty)
        let latest = Task { await fixture.router.branch("wallet").present(SelectedRoute(number: 3)) }
        for _ in 0..<1000 where fixture.engine.presentationAdmission?.isWaitingToCommit != true { await Task.yield() }
        #expect(fixture.engine.presentationAdmission?.route as? SelectedRoute == SelectedRoute(number: 3))
        #expect(fixture.engine.presentationAdmission?.isWaitingToCommit == true)
        fixture.engine.routeScopeDidLeaveView(old)
        await first.value
        await latest.value
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 3))
        #expect(fixture.engine.pendingRoute == nil)
    }

    @Test(arguments: [false, true])
    func replacementKeepsSelectionUntilPushedChildLeavesDespiteHostRefresh(cancel: Bool) async throws {
        let fixture = ReplaceFixture()
        fixture.engine.ios17NavigationStackPushWorkaround = nil
        let hostID = UUID()
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        let child = try #require(fixture.wallet.path.last)
        fixture.engine.routeScopeDidInstallInView(selected)
        fixture.engine.routeScopeDidInstallInView(child)
        let replacement = Task { await fixture.local(child).present(SelectedRoute(number: 2)) }
        for _ in 0..<1000 where fixture.wallet.path.count != 1 { await Task.yield() }
        #expect(fixture.wallet.path.first === selected)
        #expect(fixture.wallet.path.count == 1)

        if cancel {
            replacement.cancel()
            for _ in 0..<1000 where fixture.engine.pendingRoute != nil { await Task.yield() }
        }

        // SwiftUI refreshes the surviving branch host when its inline content changes.
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        for _ in 0..<1000 { await Task.yield() }
        #expect(fixture.wallet.path.first === selected)
        #expect(fixture.engine.isNavigating)
        fixture.engine.routeScopeDidLeaveView(child)
        if !cancel {
            for _ in 0..<1000 where !fixture.wallet.path.isEmpty { await Task.yield() }
            fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
            fixture.engine.routeScopeDidLeaveView(selected)
        } else if fixture.wallet.path.first !== selected {
            fixture.engine.routeScopeDidLeaveView(selected)
        }
        await replacement.value
        #expect(!fixture.engine.isNavigating)
        #expect(fixture.engine.pendingRoute == nil)
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: cancel ? 1 : 2))
    }

    @Test func refreshedBranchHostCanResumeReplacementWithoutAPushedChild() async throws {
        let fixture = ReplaceFixture()
        let hostID = UUID()
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.engine.routeScopeDidInstallInView(selected)
        let replacement = Task { await fixture.engine.requestRouteWhenReady(
            SelectedRoute(number: 2), origin: RouteRequestOrigin(scope: selected)
        ) }
        for _ in 0..<1000 where !fixture.wallet.path.isEmpty { await Task.yield() }
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        for _ in 0..<1000 where fixture.wallet.path.isEmpty { await Task.yield() }

        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 2))
        #expect(fixture.engine.isNavigating)
        fixture.engine.routeScopeDidLeaveView(selected)
        #expect(await replacement.value === fixture.wallet.path.first)
        #expect(!fixture.engine.isNavigating)
    }

    @Test(arguments: [false, true])
    func latestReplacementDuringChildPopKeepsTheSiblingColumn(rejectLatest: Bool) async throws {
        let fixture = ReplaceFixture()
        fixture.engine.ios17NavigationStackPushWorkaround = nil
        let hostID = UUID()
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        await fixture.local(fixture.sidebar).present(SiblingRoute())
        let sibling = try #require(fixture.sidebar.path.first)
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        let child = try #require(fixture.wallet.path.last)
        fixture.engine.routeScopeDidInstallInView(selected)
        fixture.engine.routeScopeDidInstallInView(child)
        let first = Task { await fixture.local(child).present(SelectedRoute(number: 2)) }
        for _ in 0..<1000 where fixture.wallet.path.count != 1 { await Task.yield() }
        let latest = Task {
            if rejectLatest { await fixture.router.branch("wallet").present(DroppedRoute()) }
            else { await fixture.router.branch("wallet").present(SelectedRoute(number: 3)) }
        }
        if rejectLatest {
            await latest.value
        } else {
            for _ in 0..<1000 where fixture.engine.presentationAdmission?.isWaitingToCommit != true { await Task.yield() }
            #expect(fixture.engine.presentationAdmission?.route as? SelectedRoute == SelectedRoute(number: 3))
            #expect(fixture.engine.presentationAdmission?.isWaitingToCommit == true)
        }
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        for _ in 0..<1000 { await Task.yield() }
        #expect(fixture.wallet.path.first === selected)
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.sidebar.path.first === sibling)
        #expect(fixture.engine.isNavigating)

        fixture.engine.routeScopeDidLeaveView(child)
        for _ in 0..<1000 where !fixture.wallet.path.isEmpty { await Task.yield() }
        fixture.engine.hostDidAttach(fixture.wallet, view: nil, id: hostID)
        #expect(fixture.wallet.path.isEmpty)
        fixture.engine.routeScopeDidLeaveView(selected)
        await first.value
        await latest.value
        #expect(fixture.wallet.path.count == 1)
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: rejectLatest ? 2 : 3))
        #expect(fixture.sidebar.path.first === sibling)
        #expect(!fixture.engine.isNavigating)
        #expect(fixture.engine.pendingRoute == nil)
    }

    @Test(arguments: [false, true]) func replacementPopsInstalledChildBeforeReplacingSelection(useIOS17Workaround: Bool) async throws {
        let fixture = ReplaceFixture()
        fixture.engine.ios17NavigationStackPushWorkaround = useIOS17Workaround ? IOS17NavigationStackPushWorkaround() : nil
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        let child = try #require(fixture.wallet.path.last)
        fixture.engine.routeScopeDidInstallInView(child)

        let replacement = Task { await fixture.router.branch("wallet").present(SelectedRoute(number: 2)) }
        while fixture.wallet.path.count != 1 { await Task.yield() }
        #expect(fixture.wallet.path.first === selected)
        #expect(fixture.engine.isNavigating)

        fixture.engine.routeScopeDidLeaveView(child)
        await replacement.value
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 2))
        #expect(fixture.engine.isNavigating == false)
    }

    @Test(arguments: [false, true]) func stagedReplacementKeepsLatestRequest(useIOS17Workaround: Bool) async throws {
        let fixture = ReplaceFixture()
        fixture.engine.ios17NavigationStackPushWorkaround = useIOS17Workaround ? IOS17NavigationStackPushWorkaround() : nil
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(ChildRoute())
        let child = try #require(fixture.wallet.path.last)
        fixture.engine.routeScopeDidInstallInView(child)

        let first = Task { await fixture.router.branch("wallet").present(SelectedRoute(number: 2)) }
        while fixture.wallet.path.count != 1 { await Task.yield() }
        let latest = Task { await fixture.router.branch("wallet").present(SelectedRoute(number: 3)) }
        for _ in 0..<1000 where fixture.engine.presentationAdmission?.isWaitingToCommit != true { await Task.yield() }
        #expect(fixture.engine.presentationAdmission?.route as? SelectedRoute == SelectedRoute(number: 3))
        #expect(fixture.engine.presentationAdmission?.isWaitingToCommit == true)

        fixture.engine.routeScopeDidLeaveView(child)
        await first.value
        await latest.value
        #expect(fixture.wallet.path.first?.route as? SelectedRoute == SelectedRoute(number: 3))
        #expect(fixture.engine.pendingRoute == nil)
    }

    @Test func selectionDoesNotBlockASharedModal() async throws {
        let fixture = ReplaceFixture()
        await fixture.router.branch("wallet").present(SelectedRoute(number: 1))
        let selected = try #require(fixture.wallet.path.first)
        fixture.installChildren(on: selected)
        await fixture.local(selected).present(OverlayRoute())
        #expect(selected.modalRoot === fixture.engine.root)
        #expect(fixture.engine.tree.root.modal != nil)
        #expect(fixture.engine.tree.currentModalScope?.route is OverlayRoute)
        #expect(fixture.engine.routePresentation(from: fixture.wallet, matching: .replace)?.scope === selected)
    }

    @Test func localReplacementUsesItsDeclaringSlotAndHostProvenance() async throws {
        let fixture = ReplaceFixture()
        await fixture.local(fixture.sidebar).present(SiblingRoute())
        let container = try #require(fixture.sidebar.path.first)
        let hostID = RoutePresentationHostID()
        container.defineTestMap(id: nil, selection: nil, definitions: [
            RouteScopeDeclaration(routes: testDeclaration(testDestination(SelectedRoute.self), presentation: .init(style: .replace))._routeDeclarations),
        ])
        container.bindRoutingHost(hostID, automatic: false)
        await fixture.local(container).present(SelectedRoute(number: 1))
        await fixture.local(container).present(SelectedRoute(number: 2))
        #expect(fixture.sidebar.path.count == 2)
        #expect(fixture.sidebar.path.first === container)
        #expect(fixture.wallet.path.isEmpty)
        #expect(fixture.engine.routePresentation(from: container, matching: .replace,
            hostedBy: hostID)?.scope.route as? SelectedRoute == SelectedRoute(number: 2))
        #expect(fixture.engine.routePresentation(from: container, matching: .replace,
            hostedBy: RoutePresentationHostID()) == nil)
    }


}

@MainActor
private struct ReplaceFixture {
    let owner = RootRouter()
    var router: Router { owner.current }
    var engine: RouterEngine { owner.engine }
    let selection = ReplaceBranchSelection()
    let sidebar: RouteScope
    let wallet: RouteScope

    init(concurrent: Bool = true) {
        let engine = owner.engine
        @Bindable var selection = selection
        engine.root.defineTestMap(id: nil,
            selection: AnyRouteBranchSelection($selection.value), concurrent: concurrent,
            definitions: Branch("sidebar") { testDeclaration(testDestination(SiblingRoute.self), presentation: .init(style: .push)) }.routeScopeDeclarations
                + Branch("wallet") { testDeclaration(testDestination(SelectedRoute.self), presentation: .init(style: .replace)) }.routeScopeDeclarations)
        sidebar = engine.root.branchScopes["sidebar"]!
        wallet = engine.root.branchScopes["wallet"]!

    }

    func local(_ scope: RouteScope) -> Router { Router(engine: engine, scope: scope) }
    func mountWallet() { engine.resumePendingRoute(for: "wallet", in: engine.root) }
    func installChildren(on selected: RouteScope) {
        selected.defineTestMap(id: nil, selection: nil, definitions: [
            RouteScopeDeclaration(routes: testDeclaration(testDestination(ChildRoute.self), presentation: .init(style: .push))._routeDeclarations
                + testDeclaration(testDestination(OverlayRoute.self), presentation: .init(style: .cover(.slide)))._routeDeclarations),
        ])
    }
}

@MainActor
@Observable
private final class ReplaceBranchSelection { var value = "sidebar" }

private struct SelectedRoute: Route, Equatable {
    let number: Int
    func destination() -> some View { Text("Selected \(number)") }
}
private struct ChildRoute: Route { func destination() -> some View { Text("Child") } }
private struct SiblingRoute: Route { func destination() -> some View { Text("Sibling") } }
private struct OverlayRoute: Route { func destination() -> some View { Text("Overlay") } }

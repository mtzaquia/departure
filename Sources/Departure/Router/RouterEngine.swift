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
import Observation

@Observable
final class RouterEngine: Identifiable, Equatable {
    typealias UnwindTarget = Router.UnwindTarget

    /// Stable identity for this router instance.
    @ObservationIgnored let id = UUID()

    @ObservationIgnored private var isConfigured = false
#if DEBUG
    @ObservationIgnored private(set) var hasTracedMapAdoption = false
#endif

    let tree: RouteTree

    @ObservationIgnored
    var pendingRoute: PendingNavigation?

    @ObservationIgnored var presentationAdmission: PresentationRequest?
    @ObservationIgnored var bufferedPresentationRequest: PresentationRequest?
    @ObservationIgnored var acceptedPresentationRequest: PresentationRequest?

    var isPresentationRequestInProgress: Bool {
        presentationAdmission != nil || acceptedPresentationRequest != nil
    }

    /// Operations retain their outgoing projections until native teardown completes.
    var navigationOperations: [NavigationOperation] = []

    var isNavigating: Bool { !navigationOperations.isEmpty }

    @ObservationIgnored
    var routeGraphMutationDepth = 0

    @ObservationIgnored
    var ios17NavigationStackPushWorkaround: (any IOS17NavigationStackPushWorkaroundHandling)? =
        IOS17NavigationStackPushWorkaroundFactory.makeForCurrentPlatform()

    var activeRouteScopeID: ObjectIdentifier { ObjectIdentifier(currentRouteScope) }

    var root: RouteScope {
        tree.root
    }

    var currentRouteScope: RouteScope {
        tree.currentRouteScope
    }

    /// Creates an empty router.
    init(routes: RootRouteMap? = nil) {
        let root = RouteScope(id: UUID(), route: nil)
        if let routes {
            isConfigured = true
            root.useDefinitions(RouteDefinitions(routes.scopeDeclarations, id: routes.scopeID))
        }
        self.tree = RouteTree(root: root)
    }

    func configureMap(_ map: RootRouteMap) {
        guard !isConfigured else { return }
        isConfigured = true
        root.useDefinitions(RouteDefinitions(map.scopeDeclarations, id: map.scopeID))
    }

#if DEBUG
    /// Logs the compiled map once after its WithRouter host actually appears.
    @discardableResult
    func traceMapAdoption() -> Bool {
        guard !hasTracedMapAdoption, Departure.debug == .trace else { return false }
        hasTracedMapAdoption = true
        log.departureDebug(.mapAdopted(definitions: root.definitions, ownerID: id))
        return true
    }
#endif

    /// Requests a route presentation.
    ///
    /// Returns after insertion or reuse, including deferred parent-host staging, or when the
    /// request ends without presentation. It does not wait for the destination view to mount.
    func present(_ route: any Route) async {
        await requestRouteWhenReady(route)
    }

    /// Applies an unwind policy relative to the current scope.
    ///
    /// This method returns after the unwind request has resolved, the router path has been updated,
    /// and any removed installed route scopes have left the view hierarchy.
    ///
    /// - Parameter target: The policy to apply from the current scope.
    /// - Returns: Whether the unwind request was accepted.
    @discardableResult
    func unwind(_ target: UnwindTarget) async -> Bool {
        await unwindAndWait(target)
    }

    /// Applies an unwind policy and delivers a payload to a matching ``UnwindHandler``.
    ///
    /// This method returns after the unwind request has resolved, the router path has been updated,
    /// and any removed installed route scopes have left the view hierarchy.
    ///
    /// - Parameters:
    ///   - target: The policy to apply from the current scope.
    ///   - payload: A value delivered to a matching ``UnwindHandler``.
    /// - Returns: Whether the unwind request was accepted.
    @discardableResult
    func unwind<Payload>(_ target: UnwindTarget, payload: Payload) async -> Bool {
        await unwindAndWait(target, payload: payload)
    }

    /// Performs an action from the current route scope.
    func perform(_ action: any Action) async {
        await performAction(action)
    }

    static func == (lhs: RouterEngine, rhs: RouterEngine) -> Bool {
        lhs.id == rhs.id
    }
}

extension RouterEngine {
    func mutateRouteGraph(_ mutation: () -> Void) {
        routeGraphMutationDepth += 1
        mutation()
        routeGraphMutationDepth -= 1

        if routeGraphMutationDepth == 0 {
            discardInvalidBranchPresentation()
            ios17NavigationStackPushWorkaround?.routeGraphDidMutate(in: self)
            #if DEBUG
            tree.validateInvariants()
            #endif
        }
    }

    func synchronizeBranchSelection(ownedBy owner: RoutePresentationHostID, in scope: RouteScope, restoring: Bool = false) {
        guard scope.branchContainer != nil, tree.routePath(containing: scope) != nil else { return }
        guard !restoring, let selection = scope.branchSelection(ownedBy: owner) else {
            scope.restoreBranchSelection()
            return
        }
        let (_, dismissal) = commitBranchSelection(selection.value(), in: scope, writesBinding: false)
        if let dismissal {
            Task { await performPlannedUnwind(dismissal) }
        }
    }

    /// Resolves a command's captured origin; an absent origin is the internal
    /// current-scope lookup used by engine operations.
    func navigationSource(_ origin: RouteRequestOrigin?, reportsMissingBranch: Bool = false) -> RouteScope? {
        guard let origin else { return currentRouteScope }
        switch origin.resolve(in: tree) {
        case let .resolved(scope): return scope
        case let .missingBranch(warning):
            if reportsMissingBranch { log.departureWarning(warning) }
            return nil
        case .inactive: return nil
        }
    }

}

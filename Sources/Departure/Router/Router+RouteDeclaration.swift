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

import Foundation

extension RouterEngine {
    @discardableResult
    func requestAdmittedRoute(_ route: some Route, origin: RouteRequestOrigin,
                              request: PresentationRequest) async -> RouteScope? {
        #if DEBUG
        guard DepartureLogTrace.id != nil else {
            return await DepartureLogTrace.$id.withValue(DepartureLogTrace.nextID(prefix: "r")) {
                await requestAdmittedRoute(route, origin: origin, request: request)
            }
        }
        #endif

        log.departureDebug(.routeRequested(route: route))

        let resolvedRoute = await resolveRouteChain(startingWith: route)
        guard let resolvedRoute else { return nil }

        if isNavigating {
            if hasPresentationAwaitingInsertion {
                guard await waitToCommitPresentation(request, origin: origin) else { return nil }
            } else {
                // A resolver can finish while an independently requested unwind
                // is active. Its latest waiter still owns the next turn.
                guard bufferedPresentationRequest == nil,
                      await waitForNavigation(resolvedRoute, origin: origin) else { return nil }
            }
        }
        return await presentResolvedRoute(resolvedRoute, origin: origin, request: request)
    }

    private func presentResolvedRoute(_ resolvedRoute: any Route, origin: RouteRequestOrigin,
                                      request: PresentationRequest) async -> RouteScope? {
        guard let source = navigationSource(origin), !Task.isCancelled else { return nil }
        let routeType = type(of: resolvedRoute)
        log.departureDebug(.routeLookupStarted(
            routeType: routeType,
            activePath: tree.currentRoutePath.departureDebugPathDescription
        ))
        guard let binding = tree.resolvePresentation(
            of: resolvedRoute, from: source, includingBranches: origin.branches.isEmpty
        ) else {
            log.departureWarning(.routeDroppedNoDeclaration(routeType: routeType))
            return nil
        }
        guard let match = binding.declaration else {
            log.departureWarning("Route `\(routeType)` was ignored because its declarations conflict. "
                + "For competing branches, use router.branch(_:) to choose one.")
            return nil
        }
        guard match.declaration.destination != nil else {
            log.departureWarning("Route `\(routeType)` was ignored because its matched declaration has no destination builder.")
            return nil
        }

        let isCurrent = match.action.keepsSource
        let branchOwner = isCurrent ? source : (match.branchID == nil ? match.presentingScope : match.declaringScope)
        let activations = match.declaration.isGlobal ? [] : branchOwner.enclosingBranches
        guard activations.allSatisfy({ canActivateBranch($0.branch, in: $0.owner) }) else { return nil }
        if !isCurrent {
            guard !match.presentingScope.hasConflictingPresentationHosts, tree.declarationIsCurrent(match) else { return nil }
            if let branch = match.branchID, !canActivateBranch(branch, in: match.declaringScope) { return nil }
        }

        // A no-op keeps the accepted insertion unless the request reveals a
        // different branch. A replacement claims the turn before its first mutation.
        guard !Task.isCancelled else { return nil }
        let switchesBranch = activations.contains { !$0.owner.participates(inBranch: $0.branch) }
            || waitsForBranchActivation(for: match)
        if !isCurrent || activations.contains(where: { $0.owner.activeBranch != $0.branch }) {
            acceptPresentationRequest(request)
        }
        for (owner, branch) in activations.reversed() {
            guard await activateBranch(branch, in: owner, request: request) else { return nil }
        }
        guard activations.allSatisfy({ $0.owner.participates(inBranch: $0.branch) }) else { return nil }

        if isCurrent {
            guard let currentRoute = source.route, source.belongs(to: tree) else { return nil }
            log.departureDebug(.routeNoOpEquivalent(route: resolvedRoute, currentRoute: currentRoute))
            return source
        }
        log.departureDebug(.routeMatched(route: resolvedRoute, match: match))
        log.departureDebug(.routeAcceptedAppend(route: resolvedRoute))
        if switchesBranch, let global = tree.presentationUnwindPlan(after: match).removedScopes.last(where: {
            $0.presentationDeclaration?.isGlobal == true
        }) {
            if let branch = match.branchID {
                guard await activateBranch(branch, in: match.declaringScope, request: request) else { return nil }
            }
            // A route that would displace the foreground can wait after selecting
            // its branch. Leave admission available for other routing requests.
            releasePresentationAdmission(request)
            let ready = await RouteScopeReadiness.wait(in: global, while: {
                self.acceptedPresentationRequest === request && self.navigationSource(origin) != nil
                    && match.presentingScope.belongs(to: self.tree) && match.presentingScope.participatesInNavigation
            }, until: { !global.belongs(to: self.tree) && !self.isNavigating })
            guard ready, await canResumePresentation(request),
                  match.presentingScope.belongs(to: tree), match.presentingScope.participatesInNavigation
            else { return nil }
            return await presentResolvedRoute(resolvedRoute, origin: origin, request: request)
        }
        return await appendRoute(resolvedRoute, after: match, request: request)
    }

    private func resolveRouteChain(startingWith route: any Route) async -> (any Route)? {
        var candidate = route

        while !Task.isCancelled {
            let resolution: RouteResolution = await candidate.resolveRoute()
            switch resolution {
            case .allow:
                return candidate

            case .reroute(let rerouted):
                log.departureDebug(.routeRerouted(from: candidate, to: rerouted))
                candidate = rerouted

            case .drop:
                log.departureDebug(.routeDroppedResolution)
                return nil
            }
        }
        return nil
    }
}

extension RouterEngine {
    struct ResolvedRouteTarget {
        enum LookupStrategy: Equatable {
            case currentPath
            case global
            case selectedBranch
            case rootDeclarations
        }

        enum Action {
            case keep
            case reuse(RouteScope)
            case insert

            var keepsSource: Bool {
                if case .keep = self { return true }
                return false
            }
        }

        let presentingScope: RouteScope
        let declaringScope: RouteScope
        let declaration: AnyRouteDeclaration
        let lookupStrategy: LookupStrategy
        let action: Action

        var branchID: AnyHashable? {
            presentingScope.ancestry.first { $0.branchID != nil && $0.parent === declaringScope }?.branchID
        }
        var presentationPath: RoutePath { presentingScope.path }
        var declaringPath: RoutePath { declaringScope.path }
        var presentationHostID: RoutePresentationHostID? { presentingScope.presentationHostID }
    }
}

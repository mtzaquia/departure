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
            log.departureWarning("Route `\(routeType)` was ignored because its declarations conflict.")
            return nil
        }
        guard match.declaration.destination != nil else {
            log.departureWarning("Route `\(routeType)` was ignored because its matched declaration has no destination builder.")
            return nil
        }

        let isCurrent = source.route?._isEqual(to: resolvedRoute) == true
            && source.attachedPresentationDeclaration(presentedBy: match.presentingScope,
                matching: match.declaration.presentationKind, hostedBy: match.presentationHostID) != nil
        let branchOwner = isCurrent ? source : (match.branchID == nil ? match.presentingScope : match.declaringScope)
        let activations = match.declaration.isGlobal ? [] : branchActivations(for: branchOwner)
        guard activations.allSatisfy({ canActivateBranch($0.branch, in: $0.owner) }) else { return nil }
        if !isCurrent {
            guard !match.presentingScope.hasConflictingPresentationHosts, tree.declarationIsCurrent(match) else { return nil }
            if let branch = match.branchID, !canActivateBranch(branch, in: match.declaringScope) { return nil }
        }

        // A no-op keeps the accepted insertion unless the request reveals a
        // different branch. A replacement claims the turn before its first mutation.
        guard !Task.isCancelled else { return nil }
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

        let presentingScope: RouteScope
        let declaringScope: RouteScope
        let declaration: AnyRouteDeclaration
        let lookupStrategy: LookupStrategy

        var branchID: AnyHashable? {
            presentingScope.ancestry.first { $0.branchID != nil && $0.parent === declaringScope }?.branchID
        }
        var presentationPath: RoutePath { presentingScope.routePath }
        var declaringPath: RoutePath { declaringScope.routePath }
        var presentationHostID: RoutePresentationHostID? { presentingScope.presentationHostID }
    }
}

extension RouterEngine {
    private func branchActivations(for scope: RouteScope) -> [(owner: RouteScope, branch: AnyHashable)] {
        scope.ancestry.compactMap { source in
            guard let branch = source.branchID, let previous = source.previousScopeInTree else { return nil }
            return (previous, branch)
        }
    }
}

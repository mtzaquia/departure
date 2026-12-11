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

protocol IOS17NavigationStackPushWorkaroundHandling: AnyObject {
    func pushHostIdentity(
        for branch: AnyHashable,
        in parentScope: RouteScope?,
        router: RouterEngine
    ) -> Bool
    func interceptDismissal(
        of presentation: PresentedRoute,
        matching presentationKind: RoutePresentationKind,
        in router: RouterEngine
    ) -> Bool
    func routeGraphDidMutate(in router: RouterEngine)
    func routeScopeDidInstall(_ routeScope: RouteScope)
    func routeScopeDidLeave(_ routeScope: RouteScope, in router: RouterEngine)
    func startViewExitWatchdogs(for routeScopes: [RouteScope], in router: RouterEngine)
}

enum IOS17NavigationStackPushWorkaroundFactory {
    static func makeForCurrentPlatform() -> (any IOS17NavigationStackPushWorkaroundHandling)? {
#if os(iOS)
        if #unavailable(iOS 18) {
            return IOS17NavigationStackPushWorkaround()
        }
#endif
        return nil
    }
}

/// Reconciles erratic `NavigationStack` push binding write-backs on iOS 17.
///
/// The concrete workaround is unavailable from iOS 18 onward. Keep its engine touchpoints routed
/// through ``IOS17NavigationStackPushWorkaroundHandling`` so this file and those hooks can be
/// removed together when Departure no longer supports iOS 17.
@available(iOS, introduced: 17, obsoleted: 18, message: "Remove the iOS 17 NavigationStack push workaround")
final class IOS17NavigationStackPushWorkaround: IOS17NavigationStackPushWorkaroundHandling {
    struct PendingDismissal {
        let id = UUID()
        let scope: RouteScope
        let retainedScope: RouteScope
        var routePath: RoutePath { scope.routePath }
        let unwindPlan: RouteTree.UnwindPlan
        let presentationOriginID: ObjectIdentifier?
    }

    var viewExitTimeout: Duration = .seconds(2)

    private var pendingDismissals: [ObjectIdentifier: PendingDismissal] = [:]
    private var viewExitWatchdogs: [ObjectIdentifier: Task<Void, Never>] = [:]

    func pushHostIdentity(
        for branch: AnyHashable,
        in parentScope: RouteScope?,
        router: RouterEngine
    ) -> Bool {
        // Observe the active position derived from X/Y/Z state when choosing a concurrent host.
        _ = router.activeRouteScopeID
        guard parentScope?.isConcurrent == true else { return true }
        return parentScope?.activeBranch == branch
    }

    func interceptDismissal(
        of presentation: PresentedRoute,
        matching presentationKind: RoutePresentationKind,
        in router: RouterEngine
    ) -> Bool {
        guard presentationKind == .push else {
            return false
        }

        // iOS 17 may write nil while revealing a branch, before NavigationStack has mounted
        // the newly appended destination. An unseen push cannot be a user dismissal.
        guard presentation.scope.hasEverInstalled else {
            return true
        }

        guard presentation.scope.isInstalledInView else {
            return false
        }

        guard let dismissal = makePendingDismissal(for: presentation.scope, in: router) else {
            log.departureDebug(.ios17PushDismissalDropped(scope: presentation.scope))
            return true
        }

        pendingDismissals[ObjectIdentifier(presentation.scope)] = dismissal
        log.departureDebug(.ios17PushDismissalDeferred(scope: presentation.scope))
        return true
    }

    func routeGraphDidMutate(in router: RouterEngine) {
        reconcilePendingDismissals(in: router)
    }

    func routeScopeDidInstall(_ routeScope: RouteScope) {
        let scopeID = ObjectIdentifier(routeScope)
        guard let dismissal = pendingDismissals[scopeID] else {
            return
        }

        invalidate(dismissal)
    }

    func routeScopeDidLeave(_ routeScope: RouteScope, in router: RouterEngine) {
        cancelViewExitWatchdog(for: routeScope)
        reconcilePendingDismissals(in: router)

        let scopeID = ObjectIdentifier(routeScope)
        guard let dismissal = pendingDismissals[scopeID] else {
            return
        }

        Task { @MainActor [weak self, weak router, weak routeScope] in
            // A reinstall or graph mutation invalidates the captured dismissal before this
            // main-actor handoff commits it. Native exit, rather than a yield, authorizes the pop.
            guard let self, let router, let routeScope else {
                return
            }

            guard pendingDismissals[scopeID]?.id == dismissal.id else {
                return
            }

            guard routeScope.isInstalledInView == false else {
                return
            }

            guard isValid(dismissal, in: router) else {
                invalidate(dismissal)
                return
            }

            pendingDismissals[scopeID] = nil
            log.departureDebug(.ios17PushDismissalResumed(scope: routeScope))
            complete(dismissal, in: router)
        }
    }

    func startViewExitWatchdogs(for routeScopes: [RouteScope], in router: RouterEngine) {
        for routeScope in routeScopes {
            let scopeID = ObjectIdentifier(routeScope)
            guard let hostID = routeScope.hostID, viewExitWatchdogs[scopeID] == nil else {
                continue
            }

            viewExitWatchdogs[scopeID] = Task { @MainActor [weak self, weak router, weak routeScope] in
                do {
                    try await Task.sleep(for: self?.viewExitTimeout ?? .seconds(2))
                } catch {
                    return
                }

                guard let self, let router, let routeScope else {
                    return
                }

                viewExitWatchdogs[scopeID] = nil
                guard routeScope.isInstalledInView else {
                    return
                }

                if routeScope.hostID != hostID {
                    // The old deadline cannot detach a newer host. Keep the scope's exit
                    // wait protected by a fresh watchdog for the accepted replacement.
                    startViewExitWatchdogs(for: [routeScope], in: router)
                    return
                }

                log.departureDebug(.ios17ViewExitWaitTimedOut(scope: routeScope))
                router.hostDidDetach(routeScope, id: hostID)
            }
        }
    }

    private func makePendingDismissal(
        for presentationScope: RouteScope,
        in router: RouterEngine
    ) -> PendingDismissal? {
        guard
            let routePath = router.tree.routePath(containing: presentationScope),
            routePath.scopes.contains(where: { $0 === presentationScope }),
            let retained = routePath.scope(before: presentationScope),
            presentationScope.presentationDeclaration?.presentationKind == .push
        else {
            return nil
        }

        let plan = router.nativeDismissalPlan(for: presentationScope, retaining: retained)
        guard isActivePresentationPath(routePath, in: router) || plan.survivingGlobal != nil else { return nil }
        return PendingDismissal(
            scope: presentationScope,
            retainedScope: retained,
            unwindPlan: plan,
            presentationOriginID: presentationScope.presentationOrigin.map(ObjectIdentifier.init)
        )
    }

    private func isValid(_ dismissal: PendingDismissal, in router: RouterEngine) -> Bool {
        let scope = dismissal.scope
        guard router.tree.routePath(containing: scope) === dismissal.routePath,
              dismissal.routePath.scopes.contains(where: { $0 === scope }),
              dismissal.routePath.scope(before: scope) === dismissal.retainedScope,
              scope.presentationDeclaration?.presentationKind == .push,
              scope.presentationOrigin.map(ObjectIdentifier.init) == dismissal.presentationOriginID
        else {
            return false
        }

        let currentPlan = router.nativeDismissalPlan(for: scope, retaining: dismissal.retainedScope)
        guard isActivePresentationPath(dismissal.routePath, in: router) || currentPlan.survivingGlobal != nil else { return false }
        return hasSameStructure(dismissal.unwindPlan, currentPlan)
    }

    private func reconcilePendingDismissals(in router: RouterEngine) {
        let invalidDismissals = pendingDismissals.values.filter {
            isValid($0, in: router) == false
        }

        for dismissal in invalidDismissals {
            invalidate(dismissal)
        }
    }

    private func invalidate(_ dismissal: PendingDismissal) {
        let scopeID = ObjectIdentifier(dismissal.scope)
        guard pendingDismissals[scopeID]?.id == dismissal.id else {
            return
        }

        pendingDismissals[scopeID] = nil
        log.departureDebug(.ios17PushDismissalDropped(scope: dismissal.scope))
    }

    private func isActivePresentationPath(_ routePath: RoutePath, in router: RouterEngine) -> Bool {
        guard let owner = routePath.owner, owner.belongs(to: router.tree) else { return false }
        let tree = router.tree
        return routePath === tree.rootPath
            || tree.activeBranchPaths().contains(where: { $0 === routePath })
    }

    private func complete(_ dismissal: PendingDismissal, in router: RouterEngine) {
        router.performPresentationDismissalUnwind(for: dismissal.scope)
    }

    private func cancelViewExitWatchdog(for routeScope: RouteScope) {
        viewExitWatchdogs.removeValue(forKey: ObjectIdentifier(routeScope))?.cancel()
    }

    private func hasSameStructure(
        _ first: RouteTree.UnwindPlan,
        _ second: RouteTree.UnwindPlan
    ) -> Bool {
        guard first.survivingGlobal === second.survivingGlobal,
              first.retainedScopes.count == second.retainedScopes.count,
              first.preservedPaths.count == second.preservedPaths.count,
              first.removedScopes.elementsEqual(second.removedScopes, by: { $0 === $1 })
        else {
            return false
        }

        guard first.retainedScopes.allSatisfy({ retained in
            second.retainedScopes.contains { $0 === retained }
        }) else { return false }

        return first.preservedPaths.allSatisfy { path in
            second.preservedPaths.contains {
                $0.routePath === path.routePath
                && $0.scopes.elementsEqual(path.scopes, by: { $0 === $1 })
            }
        }
    }
}

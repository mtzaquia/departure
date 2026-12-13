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
    func appendRoute(_ route: any Route, after match: ResolvedRouteTarget,
                     request: PresentationRequest) async -> RouteScope? {
        guard match.presentingScope.belongs(to: tree), !match.presentingScope.hasConflictingPresentationHosts,
              !Task.isCancelled else { return nil }
        guard await prepareReplacement(after: match, request: request) else { return nil }

        // Preparation may remove the requesting child. Its captured presentation anchor
        // must remain in the live navigation tree for the accepted navigation to continue.
        guard match.presentingScope.belongs(to: tree), !Task.isCancelled else { return nil }
        if case let .reuse(equivalent) = match.action {
            guard await activateBranch(for: match, request: request),
                  equivalent.belongs(to: tree), equivalent.presentationOrigin === match.presentingScope,
                  tree.declarationIsCurrent(match) else { return nil }
            return await reuseEquivalentRoute(route, at: equivalent,
                plan: tree.presentationUnwindPlan(after: match, retaining: equivalent))
        }

        log.departureDebug(.routeAppendPreparing(route: route, match: match))
        return await commitPresentation(route, after: match, unwinding: tree.presentationUnwindPlan(after: match),
            request: request)
    }

    /// Keep an inline selection's native stack until its pushed children finish popping.
    private func prepareReplacement(after match: ResolvedRouteTarget, request: PresentationRequest) async -> Bool {
        guard match.declaration.presentationKind == .replace,
              let replacing = routePresentation(from: match.presentingScope, matching: .replace,
                  hostedBy: match.presentationHostID)?.scope,
              let path = tree.routePath(containing: replacing),
              path.scopesRemoved(after: replacing).contains(where: {
                  $0.presentationDeclaration?.presentationKind == .push
              }) else { return true }

        let plan = RouteTree.UnwindPlan(retaining: [replacing], reason: .presentation)
        let operation = beginNavigationOperation(plan: plan)
        await removeForPresentation(operation, request: request)
        return await canResumePresentation(request)
    }

    /// The matched presenter owns the continuation even when the caller
    /// itself leaves during crawlback. Only an insertion needs a pending slot.
    private func removeForPresentation(_ operation: NavigationOperation, request: PresentationRequest) async {
        defer { finishNavigationOperation(operation) }
        commitNavigationOperation(operation)
        guard operation.removedScopes.contains(where: \.isAwaitingPresentationEnd) else { return }
        if operation.presentation != nil { replacePendingPresentation(operation) }
        releasePresentationAdmission(request)
        await waitForNavigationOperation(operation)
        takePendingPresentation(operation)
    }

    private func commitPresentation(
        _ route: any Route,
        after match: ResolvedRouteTarget,
        unwinding plan: RouteTree.UnwindPlan,
        request: PresentationRequest
    ) async -> RouteScope? {
        let operation = beginNavigationOperation(plan: plan, presentation: .init(route: route, match: match))
        return await withTaskCancellationHandler {
            await removeForPresentation(operation, request: request)
            // Host arrival may have already inserted the destination during teardown.
            if operation.presentation != nil {
                if await canResumePresentation(request) {
                    await appendPreparedRoute(operation, request: request)
                } else {
                    operation.discardPresentation()
                    if !Task.isCancelled { log.departureDebug(.routeAppendSuperseded(route: route)) }
                }
            }
            let hostWarning: Task<Void, Never>?
            if isPendingPresentation(operation) {
                releasePresentationAdmission(request)
                hostWarning = Task { [weak self, weak operation] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if let operation, let warning = self?.branchHostWaitWarning(for: operation) {
                        log.departureWarning(warning)
                    }
                }
            } else {
                hostWarning = nil
            }
            defer { hostWarning?.cancel() }
            let destination = await operation.waitForPresentation()
            return !Task.isCancelled ? destination : nil
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPendingPresentation(operation)
            }
        }
    }

    private func appendPreparedRoute(_ operation: NavigationOperation, request: PresentationRequest) async {
        guard let presentation = operation.presentation,
              presentation.match.presentingScope.belongs(to: tree) else { operation.discardPresentation(); return }
        let match = presentation.match
        let waitsForBranchActivation = waitsForBranchActivation(for: match)
        guard await activateBranch(for: match, request: request),
              !waitsForBranchActivation || canContinueBranchPresentation(from: match.presentingScope)
        else { operation.discardPresentation(); return }
        appendOrPendRoute(operation, waitsForBranchActivation: waitsForBranchActivation)
    }

    func reuseEquivalentRoute(_ route: any Route, at destination: RouteScope, plan: RouteTree.UnwindPlan) async -> RouteScope? {
        guard !Task.isCancelled else { return nil }
        if plan.removedScopes.isEmpty {
            if let current = destination.route { log.departureDebug(.routeNoOpEquivalent(route: route, currentRoute: current)) }
        } else {
            let operation = beginNavigationOperation(plan: plan)
            commitNavigationOperation(operation)
            await completeRemoval(operation)
        }
        return destination.belongs(to: tree) && !Task.isCancelled ? destination : nil
    }

    func waitsForBranchActivation(for match: ResolvedRouteTarget) -> Bool {
        guard let branchID = match.branchID else {
            return false
        }
        let owner = match.declaringScope
        if owner.isConcurrent, owner.branchScopes[branchID] != nil { return false }
        return owner.activeBranch != branchID
    }

    private func activateBranch(for match: ResolvedRouteTarget, request: PresentationRequest) async -> Bool {
        guard let branchID = match.branchID else {
            return true
        }

        let scope = match.declaringScope

        return await activateBranch(branchID, in: scope, request: request)
    }

    func activateBranch(_ branchID: AnyHashable, in scope: RouteScope, request: PresentationRequest? = nil) async -> Bool {
        guard canActivateBranch(branchID, in: scope) else { return false }
        guard scope.activeBranch != branchID else {
            log.departureDebug(.branchActivationSkipped(branch: branchID, scope: scope))
            return true
        }

        guard let previousBranch = scope.activeBranch else { return false }
        let (didActivate, dismissal) = commitBranchSelection(branchID, in: scope, writesBinding: true)
        if didActivate {
            log.departureDebug(.branchActivated(from: previousBranch, to: branchID, scope: scope))
        } else {
            log.departureDebug(.branchActivationRejected(from: previousBranch, to: branchID, scope: scope))
        }

        guard let dismissal else { return didActivate }
        if let request { releasePresentationAdmission(request) }
        await completeRemoval(dismissal)
        if let request, !(await canResumePresentation(request)) { return false }
        return !Task.isCancelled && scope.belongs(to: tree) && scope.activeBranch == branchID
    }

    func commitBranchSelection(_ branch: AnyHashable, in scope: RouteScope, writesBinding: Bool)
        -> (accepted: Bool, dismissal: NavigationOperation?) {
        guard let previousBranch = scope.activeBranch else { return (false, nil) }
        guard previousBranch != branch else { return (true, nil) }

        var accepted = false
        var dismissal: NavigationOperation?
        mutateRouteGraph {
            accepted = scope.setActiveBranch(branch, writesBinding: writesBinding)
            guard accepted, !scope.isConcurrent, let outgoingBranch = scope.branchScopes[previousBranch],
                  let modal = scope.modal, modal.presentationDeclaration?.isGlobal != true,
                  modal.ancestry.contains(where: { $0 === outgoingBranch })
            else { return }
            if hasGlobalPresentation(startingAt: modal) {
                modal.isPendingBranchDismissal = true
                return
            }
            dismissal = beginBranchModalDismissal(modal)
        }
        return (accepted, dismissal)
    }

    private func beginBranchModalDismissal(_ modal: RouteScope) -> NavigationOperation? {
        guard let retained = modal.previousRouteScope else { return nil }
        let operation = beginNavigationOperation(plan: RouteTree.UnwindPlan(retaining: [retained], reason: .branchChange))
        commitNavigationOperation(operation)
        if operation.removedScopes.contains(where: \.isAwaitingPresentationEnd) { return operation }
        finishNavigationOperation(operation)
        return nil
    }

    func hasGlobalPresentation(startingAt modal: RouteScope) -> Bool {
        modal.presentationDeclaration?.isGlobal == true
            || RouteTree.modalStack(in: modal).contains { $0.presentationDeclaration?.isGlobal == true }
            || navigationOperations.lazy.flatMap(\.removedScopes).contains {
                $0.presentationDeclaration?.isGlobal == true && $0.isAwaitingPresentationEnd
                    && $0.ancestry.contains { $0 === modal }
            }
    }

    func dismissInactiveBranchModal() async {
        // A deselected branch's modal remains the native host of a global
        // until that global and its presentation have left.
        let stack = tree.modalStack
        let aboveLastGlobal = stack.reversed().prefix { $0.presentationDeclaration?.isGlobal != true }
        guard let modal = aboveLastGlobal.last(where: { $0.isPendingBranchDismissal && !$0.participatesInNavigation }),
              !hasGlobalPresentation(startingAt: modal),
              let dismissal = beginBranchModalDismissal(modal) else { return }
        await waitForNavigationOperation(dismissal)
        finishNavigationOperation(dismissal)
    }

    func canActivateBranch(_ branchID: AnyHashable, in scope: RouteScope) -> Bool {
        scope.belongs(to: tree)
            && !scope.hasConflictingBranchSelection
            && (scope.activeBranch == branchID || scope.branchSelection?.acceptsValue(branchID) != false)
    }

    /// Moves insertion out of the selection or native host callback; host readiness gates resumption.
    func schedulePendingRouteResume(_ operation: NavigationOperation) {
        guard
            let match = operation.presentation?.match,
            let branch = match.branchID,
            match.declaringScope.branchScopes[branch] != nil
        else {
            return
        }

        let declaringScope = match.declaringScope
        Task { @MainActor [weak self, weak declaringScope] in
            guard let self, isPendingPresentation(operation) else { return }
            guard let declaringScope, declaringScope.activeBranch == branch,
                  declaringScope.branchScopes[branch] != nil else {
                cancelPendingPresentation(operation)
                return
            }

            resumePendingRoute(for: branch, in: declaringScope)
        }
    }

    func appendOrPendRoute(_ operation: NavigationOperation, waitsForBranchActivation: Bool = false) {
        guard let presentation = operation.presentation else { return }
        let route = presentation.route
        let match = presentation.match
        guard !waitsForBranchActivation else {
            if let branchID = match.branchID {
                log.departureDebug(.routePendingWaitingForActivatedBranchHost(route: route, branch: branchID))
            }
            replacePendingPresentation(operation)
            schedulePendingRouteResume(operation)
            return
        }

        guard match.presentingScope.belongs(to: tree),
              !match.presentingScope.hasConflictingPresentationHosts,
              tree.declarationIsCurrent(match) else {
            operation.discardPresentation(); return
        }
        let appendedPath = match.presentationPath
        let scope = RouteScope(id: AnyHashable(route.id),
            route: route, definitions: match.declaration.childScope ?? .empty)
        mutateRouteGraph {
            let declaration = match.declaration
            scope.attachPresentation(to: match.presentingScope, declaration: declaration)
            appendedPath.append(scope)
        }
        log.departureDebug(.routeAppended(route: route, path: appendedPath.departureDebugPathDescription, match: match))
        operation.completePresentation(at: scope)
    }

    func resumePendingRoute(for branch: AnyHashable, in declaringScope: RouteScope) {
        guard let operation = pendingPresentation,
              let presentation = operation.presentation,
              presentation.match.branchID == branch,
              presentation.match.declaringScope === declaringScope,
              let branchScope = declaringScope.branchScopes[branch] else { return }
        // A selected tab can retain its registration while its native views are disconnected.
        // Keep the existing selection turn, then wait for the actual presenting host's arrival.
        if needsBranchPresentationHost(branchScope, for: presentation.match) { return }

        guard takePendingPresentation(operation) else { return }
        guard presentation.match.presentingScope.belongs(to: tree) else { operation.discardPresentation(); return }
        log.departureDebug(.pendingRouteResuming(route: presentation.route))
        let plan = tree.presentationUnwindPlan(after: presentation.match)
        applyUnwindPlan(plan)
        appendOrPendRoute(operation)
    }

    func discardInvalidBranchPresentation() {
        guard let operation = pendingPresentation,
              let presentation = operation.awaitingHost,
              !canContinueBranchPresentation(from: presentation.match.presentingScope) else { return }
        cancelPendingPresentation(operation)
    }

    func branchHostWaitWarning(for operation: NavigationOperation) -> DepartureWarningEvent? {
        guard isPendingPresentation(operation),
              let presentation = operation.awaitingHost,
              let branch = presentation.match.branchID,
              let branchScope = presentation.match.declaringScope.branchScopes[branch],
              needsBranchPresentationHost(branchScope, for: presentation.match) else { return nil }
        return .branchPresentationWaitingForHost(routeType: type(of: presentation.route),
            branch: branch, container: presentation.match.declaringScope)
    }

    private func canContinueBranchPresentation(from scope: RouteScope) -> Bool {
        scope.belongs(to: tree) && scope.participatesInNavigation
    }

    private func needsBranchPresentationHost(_ branch: RouteScope, for match: ResolvedRouteTarget) -> Bool {
        match.declaringScope.hasEverInstalled
            && (!branch.isAvailableForPresentation || !match.presentingScope.isAvailableForPresentation)
    }

    func applyUnwindPlan(_ plan: RouteTree.UnwindPlan, hostingGlobalAt nativeHost: RouteScope? = nil) {
        precondition(plan.survivingGlobal == nil || (plan.retainedScopes.count == 1 && nativeHost != nil))
        var effects: [(scope: RouteScope, removedCount: Int)] = []
        mutateRouteGraph {
            let global = plan.survivingGlobal
            if let global { global.previousRouteScope?.removeContinuation() }
            for scope in plan.retainedScopes {
                let path = scope.path
                let count = path.scopesRemoved(after: scope).count
                effects.append((scope, count))
                if count > 0 { path.keepThrough(scope) }
            }
            if let global, let landing = plan.retainedScopes.first, let nativeHost {
                global.reattachGlobal(after: landing, hostedBy: nativeHost)
            }
        }

        for effect in effects {
            guard effect.removedCount > 0 else {
                log.departureDebug(.pathUnchanged(keepThrough: effect.scope))
                continue
            }

            if effect.scope === effect.scope.path.owner {
                log.departureDebug(.pathCleared(removedCount: effect.removedCount))
            } else {
                log.departureDebug(.pathTrimmed(
                    keepThrough: effect.scope,
                    removedCount: effect.removedCount
                ))
            }
        }
    }

    func handleHostEvent(_ event: ViewLifecycleBridge.Event, scope: RouteScope, view: PlatformView?, id: UUID) {
        switch event {
        case .created: break
        case .installedInWindow, .updated(isInstalledInWindow: true):
            guard let view else { return }
            hostDidAttach(scope, view: view, id: id)
            #if DEBUG
            if scope === root, case .installedInWindow = event { traceMapAdoption() }
            #endif
        case .updated(isInstalledInWindow: false): scope.hostAvailabilityDidChange(id: id)
        case .ended: hostDidDetach(scope, id: id)
        }
    }

    func hostDidAttach(_ scope: RouteScope, view: PlatformView?, id: UUID) {
        let becameReady = scope.attachHost(view, id: id)
        if becameReady {
            log.departureDebug(.scopeInstalledInView(scope: scope))
            ios17NavigationStackPushWorkaround?.routeScopeDidInstall(scope)
        }
        if let operation = pendingPresentation, let match = operation.presentation?.match,
           let branch = match.branchID,
           scope === match.presentingScope || scope === match.declaringScope.branchScopes[branch] {
            // Native arrival can be delivered inline by didMoveToWindow/updateUIView.
            // Inserting here can leave SwiftUI's presentation binding at its pre-arrival value.
            schedulePendingRouteResume(operation)
        }
    }

    func hostDidDetach(_ scope: RouteScope, id: UUID) {
        guard scope.detachHost(id: id) else { return }
        log.departureDebug(.scopeUninstalledFromView(scope: scope))
        ios17NavigationStackPushWorkaround?.routeScopeDidLeave(scope, in: self)
    }

    func waitForPresentationsToEnd(_ routeScopes: [RouteScope]) async {
        let installedRouteScopes = routeScopes.filter(\.isAwaitingPresentationEnd)

        guard installedRouteScopes.isEmpty == false else {
            log.departureDebug(.viewExitWaitSkipped)
            return
        }

        log.departureDebug(.viewExitWaitStarted(installed: installedRouteScopes.count))
        ios17NavigationStackPushWorkaround?.startViewExitWatchdogs(
            for: installedRouteScopes,
            in: self
        )

        for (index, routeScope) in installedRouteScopes.enumerated() {
            await routeScope.waitUntilPresentationEnded()
            log.departureDebug(.viewExitWaitProgress(
                remaining: installedRouteScopes.count - index - 1
            ))
        }
    }

    /// Once the graph changes, caller cancellation cannot skip native teardown.
    func completeRemoval(_ operation: NavigationOperation) async {
        defer { finishNavigationOperation(operation) }
        await waitForNavigationOperation(operation)
        await dismissInactiveBranchModal()
    }

    /// Capture outgoing projections before cutting their owning edges in the live tree.
    func commitNavigationOperation(_ operation: NavigationOperation,
                                   updatedUnwindPlan: RouteTree.UnwindPlan? = nil) {
        guard let plan = operation.commit(updatedUnwindPlan: updatedUnwindPlan) else { return }
        let outgoing = outgoingPresentations(for: plan)
        if outgoing.values.contains(where: { $0 != .standard }) {
            operation.outgoing = outgoing
        }
        let nativeHost = nativeHostForSurvivingGlobal(in: plan)
        if let global = plan.survivingGlobal, global.presentation?.nativeHost !== nativeHost {
            operation.rehostingGlobal = global
            // The old native hierarchy can emit callbacks for all of its modals,
            // including the ones that remain live in the global's subtree.
            for modal in RouteTree.modalStack(in: global).reversed() { modal.endNativePresentationForRehosting() }
            global.endNativePresentationForRehosting()
        }
        applyUnwindPlan(plan, hostingGlobalAt: nativeHost)
    }

    private func waitForNavigationOperation(_ operation: NavigationOperation) async {
        defer { operation.outgoing = [:] }
        if isPendingPresentation(operation), !operation.outgoing.isEmpty {
            let modals = operation.removedScopes.filter { $0.isAwaitingPresentationEnd && $0.presentationDeclaration?.presentationKind.isModal == true }
            if !modals.isEmpty {
                await waitForPresentationsToEnd(modals)
                operation.outgoing = [:]
                guard isPendingPresentation(operation) else { return }
            }
        }
        await waitForPresentationsToEnd(operation.removedScopes)
    }

    private func outgoingPresentations(for plan: RouteTree.UnwindPlan) -> [PresentationKey: NavigationOperation.Outgoing] {
        // A departing modal tears down its nested NavigationStack as part of the same
        // transition. Keep that stack bound until the modal has left. For a push-only unwind,
        // every binding clears together, but only the outermost removed push animates so SwiftUI
        // coalesces the path change into one visible pop.
        let removed = Set(plan.removedScopes.map(ObjectIdentifier.init))
        func isDeparting(_ scope: RouteScope?) -> Bool {
            scope?.ancestry.contains { removed.contains(ObjectIdentifier($0)) } == true
        }
        let containsDepartingModal = plan.removedScopes.contains {
            $0.presentationDeclaration?.presentationKind.isModal == true
        }

        var presentations: [PresentationKey: NavigationOperation.Outgoing] = [:]
        for path in plan.preservedPaths {
            let animatesFirstPush = !containsDepartingModal && !isDeparting(path.routePath.owner)
            for scope in path.scopes {
                guard let host = scope.presentation?.nativeHost, let declaration = scope.presentationDeclaration else { continue }
                let key = PresentationKey(host, declaration.presentationKind)
                guard presentations[key] == nil else { continue }
                if containsDepartingModal, isDeparting(host),
                   !declaration.presentationKind.isModal || plan.keepsModalBindings {
                    presentations[key] = .retain(.init(scope: scope))
                } else if !containsDepartingModal, declaration.presentationKind == .push,
                          !animatesFirstPush || scope !== path.scopes.first {
                    presentations[key] = .disablePushAnimation
                } else {
                    presentations[key] = .standard
                }
            }
        }
        return presentations
    }

    func beginNavigationOperation(plan: RouteTree.UnwindPlan = .init(),
        presentation: NavigationOperation.Presentation? = nil) -> NavigationOperation {
        let operation = NavigationOperation(plan: plan, presentation: presentation)
        navigationOperations.append(operation)
        return operation
    }

    func finishNavigationOperation(_ operation: NavigationOperation) {
        guard let index = navigationOperations.firstIndex(where: { $0 === operation }) else { return }
        operation.finishTeardown()
        navigationOperations.remove(at: index)
        if !isNavigating { navigationDidFinish() }
    }

    func outgoingPresentation(for key: PresentationKey) -> NavigationOperation.Outgoing? {
        navigationOperations.reversed().lazy.compactMap { $0.outgoing[key] }.first
    }

    private func isPendingPresentation(_ operation: NavigationOperation) -> Bool {
        pendingPresentation === operation
    }

    @discardableResult
    private func takePendingPresentation(_ operation: NavigationOperation) -> Bool {
        guard isPendingPresentation(operation) else { return false }
        pendingPresentation = nil
        return true
    }

    private func cancelPendingPresentation(_ operation: NavigationOperation) {
        if takePendingPresentation(operation) { operation.discardPresentation() }
    }

    func replacePendingPresentation(_ operation: NavigationOperation?) {
        guard pendingPresentation !== operation else { return }
        pendingPresentation?.discardPresentation()
        pendingPresentation = operation
    }

    func nativeDismissalPlan(for source: RouteScope, retaining landing: RouteScope) -> RouteTree.UnwindPlan {
        RouteTree.UnwindPlan(retaining: [landing], reason: .nativeDismissal(of: source))
    }

    func nativeHostForSurvivingGlobal(in plan: RouteTree.UnwindPlan) -> RouteScope? {
        guard let global = plan.survivingGlobal, let landing = plan.retainedScopes.first else { return nil }
        if let host = global.presentation?.nativeHost, host.modalRoot === landing.modalRoot,
           landing.ancestry.contains(where: { $0 === host }) { return host }
        return landing.globalModalHost
    }
}

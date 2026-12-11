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
    func unwindPrevious(from sourceScope: RouteScope, payload: Any? = nil) async -> Bool {
        log.departureDebug(.unwindPreviousRequested)

        guard sourceScope.belongs(to: tree) else { return false }
        guard sourceScope !== root else { return false }
        guard
            let retained = sourceScope.routePath.scope(before: sourceScope)
        else {
            log.departureDebug(.unwindSkippedNoRoute)
            return false
        }

        let plan = RouteTree.UnwindPlan(retaining: [retained])
        guard plan.removedScopes.isEmpty == false else {
            log.departureDebug(.unwindSkippedNoRoute)
            return false
        }

        log.departureDebug(.unwindAccepted(
            keepThrough: retained,
            removing: plan.removedScopes.count
        ))

        return await performPlannedUnwind(beginNavigationOperation(plan: plan),
            notifying: sourceScope, payload: payload, in: retained, logsCompletion: true)
    }

    func appendRoute(_ route: any Route, after match: ResolvedRouteTarget,
                     request: PresentationRequest) async -> RouteScope? {
        guard match.presentingScope.belongs(to: tree), !match.presentingScope.hasConflictingPresentationHosts,
              !Task.isCancelled else { return nil }
        guard await prepareReplacement(after: match, request: request) else { return nil }

        // Preparation may remove the requesting child. Its captured presentation anchor
        // must remain in the live navigation tree for the accepted navigation to continue.
        guard match.presentingScope.belongs(to: tree), !Task.isCancelled else { return nil }
        if let equivalent = equivalentRouteMatch(to: route, after: match) {
            guard await activateBranch(for: match, request: request) else { return nil }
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

        let operation = beginNavigationOperation(plan: RouteTree.UnwindPlan(retaining: [replacing]))
        commitNavigationOperation(operation, preservesModalPresentationBindings: false)
        if operation.removedScopes.contains(where: \.isAwaitingPresentationEnd) {
            releasePresentationAdmission(request)
        }
        await waitForNavigationOperation(operation)
        finishNavigationOperation(operation)
        return await canResumePresentation(request)
    }

    private func commitPresentation(
        _ route: any Route,
        after match: ResolvedRouteTarget,
        unwinding plan: RouteTree.UnwindPlan,
        request: PresentationRequest
    ) async -> RouteScope? {
        let operation = beginNavigationOperation(plan: plan, presentation: .init(route: route, match: match))
        return await withTaskCancellationHandler {
            commitNavigationOperation(operation, preservesModalPresentationBindings: false)
            let shouldAppend: Bool
            if operation.removedScopes.contains(where: \.isAwaitingPresentationEnd) {
                replacePendingRoute(.presentation(operation))
                releasePresentationAdmission(request)
                await waitForNavigationOperation(operation, releasesAfterModal: true)
                shouldAppend = takePendingPresentation(operation)
            } else {
                shouldAppend = true
            }
            finishNavigationOperation(operation, continuesPresentation: shouldAppend)
            if shouldAppend {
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
            commitNavigationOperation(operation, preservesModalPresentationBindings: false)
            await performPlannedUnwind(operation)
        }
        return destination.belongs(to: tree) && !Task.isCancelled ? destination : nil
    }

    func equivalentRouteMatch(
        to route: any Route,
        after match: ResolvedRouteTarget
    ) -> RouteScope? {
        // Replacement equality belongs to the selected slot, not an equal route
        // that happens to be pushed farther down the same path.
        if match.declaration.presentationKind == .replace {
            guard let presentation = routePresentation(from: match.presentingScope, matching: .replace,
                    hostedBy: match.presentationHostID),
                  presentation.scope.route?._isEqual(to: route) == true,
                  match.presentationPath.contains(presentation.scope)
            else { return nil }
            return presentation.scope
        }
        return equivalentRouteMatch(
            to: route,
            in: match.presentationPath,
            startingAt: match.presentingScope
        )
    }

    func equivalentRouteMatch(
        to route: any Route,
        in routePath: RoutePath,
        startingAt anchor: RouteScope? = nil
    ) -> RouteScope? {
        for scope in routePath.scopes.reversed() {
            if scope.route?._isEqual(to: route) == true {
                return scope
            }

            if anchor === scope {
                return nil
            }
        }

        guard (anchor == nil || anchor === routePath.owner),
              routePath.owner?.route?._isEqual(to: route) == true
        else {
            return nil
        }

        return routePath.owner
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

        let previousBranch = scope.activeBranch
        let (didActivate, dismissal) = commitBranchSelection(branchID, in: scope, writesBinding: true)
        if didActivate {
            log.departureDebug(.branchActivated(from: previousBranch, to: branchID, scope: scope))
        } else {
            log.departureDebug(.branchActivationRejected(from: previousBranch, to: branchID, scope: scope))
        }

        guard let dismissal else { return didActivate }
        if let request { releasePresentationAdmission(request) }
        await performPlannedUnwind(dismissal)
        if let request, !(await canResumePresentation(request)) { return false }
        return !Task.isCancelled && scope.belongs(to: tree) && scope.activeBranch == branchID
    }

    func commitBranchSelection(_ branch: AnyHashable, in scope: RouteScope, writesBinding: Bool)
        -> (accepted: Bool, dismissal: NavigationOperation?) {
        let previousBranch = scope.activeBranch
        guard previousBranch != branch else { return (true, nil) }

        var accepted = false
        var dismissal: NavigationOperation?
        mutateRouteGraph {
            accepted = scope.setActiveBranch(branch, writesBinding: writesBinding)
            guard accepted, !scope.isConcurrent, let outgoingBranch = scope.branchScopes[previousBranch],
                  let modal = scope.lane.modal, modal.presentationDeclaration?.isGlobal != true,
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
        let operation = beginNavigationOperation(plan: RouteTree.UnwindPlan(retaining: [retained]))
        commitNavigationOperation(operation)
        if operation.removedScopes.contains(where: \.isAwaitingPresentationEnd) { return operation }
        finishNavigationOperation(operation)
        return nil
    }

    func hasGlobalPresentation(startingAt modal: RouteScope) -> Bool {
        modal.presentationDeclaration?.isGlobal == true
            || RouteTree.modalStack(in: modal.lane).contains { $0.presentationDeclaration?.isGlobal == true }
            || navigationOperations.lazy.flatMap(\.removedScopes).contains {
                $0.presentationDeclaration?.isGlobal == true && $0.isAwaitingPresentationEnd
                    && $0.ancestry.contains { $0 === modal }
            }
    }

    private func dismissInactiveBranchModal() async {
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
            replacePendingRoute(.presentation(operation))
            schedulePendingRouteResume(operation)
            return
        }

        replacePendingRoute(nil)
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
        guard let operation = pendingRoute?.operation,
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
        guard let operation = pendingRoute?.operation,
              case let .awaitingHost(presentation) = operation.stage,
              !canContinueBranchPresentation(from: presentation.match.presentingScope) else { return }
        cancelPendingPresentation(operation)
    }

    func branchHostWaitWarning(for operation: NavigationOperation) -> DepartureWarningEvent? {
        guard isPendingPresentation(operation),
              case let .awaitingHost(presentation) = operation.stage,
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
            if let global { global.previousRouteScope?.removeContinuation(in: global.routePath) }
            for scope in plan.retainedScopes {
                let path = scope.routePath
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

            if effect.scope === effect.scope.routePath.owner {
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
        if let operation = pendingRoute?.operation, let match = operation.presentation?.match,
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

    /// Every unwind shares notification, commit, native completion and coordinator release.
    /// Already-committed operations still complete when their requesting task is cancelled.
    @discardableResult
    func performPlannedUnwind(
        _ operation: NavigationOperation,
        notifying source: RouteScope? = nil,
        payload: Any? = nil,
        in targetScope: RouteScope? = nil,
        registeredDelivery: RouteScope.UnwindHandlerDelivery? = nil,
        nativeDismissalGeneration: Int? = nil,
        logsCompletion: Bool = false
    ) async -> Bool {
        defer { finishNavigationOperation(operation) }
        if case .preparingUnwind = operation.stage {
            guard let source, nativeDismissalGeneration != nil || (!Task.isCancelled && source.belongs(to: tree)) else {
                return false
            }
            let delivery: RouteScope.UnwindHandlerDelivery?
            let warning: DepartureWarningEvent?
            if let registeredDelivery {
                delivery = registeredDelivery
                warning = nil
            } else {
                (delivery, warning) = beginUnwindHandlerDelivery(for: source, payload: payload,
                    in: targetScope, removing: operation.removedScopes)
            }
            defer {
                if let delivery { source.releaseUnwindHandlerDelivery(delivery) }
            }
            if let delivery { await delivery.entry.value }
            // A native callback can outlive the route or native host it came from.
            // Recompute the removal from the exact live occurrence after notification.
            if let nativeDismissalGeneration {
                guard source.nativePresentationGeneration == nativeDismissalGeneration,
                      source.belongs(to: tree), let landing = source.previousRouteScope else { return false }
                commitNavigationOperation(operation, updatedUnwindPlan: nativeDismissalPlan(for: source, retaining: landing))
            } else {
                guard !Task.isCancelled && source.belongs(to: tree) else { return false }
                commitNavigationOperation(operation)
            }
            if let warning, !source.belongs(to: tree) { log.departureWarning(warning) }
        }
        await waitForNavigationOperation(operation)
        await dismissInactiveBranchModal()
        if logsCompletion {
            log.departureDebug(.unwindCompleted(path: tree.currentRoutePath.departureDebugPathDescription))
        }
        return true
    }

    /// Capture outgoing projections before cutting their owning edges in the live tree.
    func commitNavigationOperation(_ operation: NavigationOperation, preservesModalPresentationBindings: Bool = true,
                                   updatedUnwindPlan: RouteTree.UnwindPlan? = nil) {
        guard let plan = operation.commit(updatedUnwindPlan: updatedUnwindPlan) else { return }
        let outgoing = outgoingPresentations(for: plan, preservesModalPresentationBindings: preservesModalPresentationBindings)
        if outgoing.values.contains(where: { $0.retainsBinding || $0.disablesAnimation }) {
            operation.outgoing = outgoing
        }
        let nativeHost = nativeHostForSurvivingGlobal(in: plan)
        if let global = plan.survivingGlobal, global.presentation?.nativeHost !== nativeHost {
            operation.rehostingGlobal = global
            // The old native hierarchy can emit callbacks for all of its modals,
            // including the ones that remain live in the global's subtree.
            for modal in RouteTree.modalStack(in: global.lane).reversed() { modal.endNativePresentationForRehosting() }
            global.endNativePresentationForRehosting()
        }
        applyUnwindPlan(plan, hostingGlobalAt: nativeHost)
    }

    func waitForNavigationOperation(_ operation: NavigationOperation, releasesAfterModal: Bool = false) async {
        defer { operation.outgoing = [:] }
        if releasesAfterModal, !operation.outgoing.isEmpty {
            let modals = operation.removedScopes.filter { $0.isAwaitingPresentationEnd && $0.presentationDeclaration?.presentationKind.isModal == true }
            if !modals.isEmpty {
                await waitForPresentationsToEnd(modals)
                operation.outgoing = [:]
                guard isPendingPresentation(operation) else { return }
            }
        }
        await waitForPresentationsToEnd(operation.removedScopes)
    }

    func outgoingPresentations(
        for plan: RouteTree.UnwindPlan,
        preservesModalPresentationBindings: Bool = true
    ) -> [PresentationKey: NavigationOperation.Outgoing] {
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
                let retainsBinding = containsDepartingModal && isDeparting(host)
                    && (!declaration.presentationKind.isModal || preservesModalPresentationBindings)
                presentations[key] = .init(
                    presentation: .init(scope: scope),
                    retainsBinding: retainsBinding,
                    disablesAnimation: !containsDepartingModal && declaration.presentationKind == .push
                        && (!animatesFirstPush || scope !== path.scopes.first))
            }
        }
        return presentations
    }

    func beginUnwindHandlerDelivery(
        for sourceScope: RouteScope,
        payload: Any?,
        in targetScope: RouteScope?,
        removing removedScopes: [RouteScope]
    ) -> (delivery: RouteScope.UnwindHandlerDelivery?, warning: DepartureWarningEvent?) {
        let removed = Set(removedScopes.map(ObjectIdentifier.init))
        guard let sourceRoute = sourceScope.route, removed.contains(ObjectIdentifier(sourceScope)),
              sourceScope.belongs(to: tree), let targetScope, targetScope.belongs(to: tree) else { return (nil, nil) }

        let routeType = type(of: sourceRoute)
        let match: RouteScope.UnwindHandlerMatch
        switch targetScope.firstUnwindHandlerBinding(for: routeType, payload: payload, in: tree, excluding: removed) {
        case let .declared(value): match = value
        case .conflict: return (nil, nil)
        case nil:
            return (nil, payload.map { .unwindPayloadUnhandled(routeType: routeType, payloadType: type(of: $0)) })
        }

        let key = RouteScope.UnwindHandlerDelivery.Key(receiver: ObjectIdentifier(match.scope), hook: match.identity)
        if let delivery = sourceScope.unwindHandlerDeliveries[key] {
            delivery.participants += 1
            return (delivery, nil)
        }

        let entry = Task { @MainActor [weak sourceScope] in
            await withCheckedContinuation { started in
                Task { @MainActor [weak sourceScope] in
                    // The callback enters before the entry task resumes. Every
                    // unwind sharing this delivery waits for that same boundary.
                    started.resume()
                    guard sourceScope?.belongs(to: self.tree) == true, match.scope.belongs(to: self.tree) else { return }
                    await match.handler.invoke(sourceRoute, payload, match.scope.id)
                }
            }
        }
        let delivery = RouteScope.UnwindHandlerDelivery(key: key, entry: entry)
        sourceScope.unwindHandlerDeliveries[key] = delivery
        return (delivery, nil)
    }

    func beginNavigationOperation(plan: RouteTree.UnwindPlan? = nil,
        presentation: NavigationOperation.Presentation? = nil) -> NavigationOperation {
        let operation = NavigationOperation(plan: plan ?? RouteTree.UnwindPlan(), presentation: presentation)
        navigationOperations.append(operation)
        return operation
    }

    func finishNavigationOperation(_ operation: NavigationOperation, continuesPresentation: Bool = false) {
        guard let index = navigationOperations.firstIndex(where: { $0 === operation }) else { return }
        operation.outgoing = [:]
        operation.finishTeardown(awaitingHost: continuesPresentation || isPendingPresentation(operation))
        navigationOperations.remove(at: index)
        if !isNavigating {
            pendingRoute?.request?.resume(true)
            if let request = presentationAdmission, request.isWaitingToCommit {
                request.readiness.resume(true)
            }
        }
    }

    func outgoingPresentation(for key: PresentationKey) -> NavigationOperation.Outgoing? {
        navigationOperations.reversed().lazy.compactMap { $0.outgoing[key] }.first
    }

    private func isPendingPresentation(_ operation: NavigationOperation) -> Bool {
        pendingRoute?.operation === operation
    }

    @discardableResult
    private func takePendingPresentation(_ operation: NavigationOperation) -> Bool {
        guard isPendingPresentation(operation) else { return false }
        pendingRoute = nil
        return true
    }

    private func cancelPendingPresentation(_ operation: NavigationOperation) {
        if takePendingPresentation(operation) { operation.discardPresentation() }
    }

    func replacePendingRoute(_ pendingRoute: PendingNavigation?) {
        self.pendingRoute?.request?.resume()
        if let previous = self.pendingRoute?.operation, previous !== pendingRoute?.operation {
            previous.discardPresentation()
        }
        self.pendingRoute = pendingRoute
    }

    @discardableResult
    func requestRouteWhenReady(
        _ route: any Route,
        origin: RouteRequestOrigin? = nil,
        reportsMissingBranch: Bool = true
    ) async -> RouteScope? {
        let origin = origin ?? RouteRequestOrigin(scope: currentRouteScope)
        guard !Task.isCancelled, navigationSource(origin, reportsMissingBranch: reportsMissingBranch) != nil else { return nil }

        if isNavigating, presentationAdmission == nil, !hasPresentationAwaitingInsertion {
            guard await waitForNavigation(route, origin: origin) else { return nil }
            return await requestRouteWhenReady(route, origin: origin, reportsMissingBranch: false)
        }
        let request = PresentationRequest(route)
        guard await beginPresentationRequest(request) else { return nil }
        defer { finishPresentationRequest(request) }
        if isNavigating, !hasPresentationAwaitingInsertion {
            guard bufferedPresentationRequest == nil,
                  await waitForNavigation(route, origin: origin) else { return nil }
        }
        guard !Task.isCancelled, navigationSource(origin) != nil else { return nil }
        // A ready caller still occupies the latest slot until it resumes.
        if pendingRoute?.request != nil { replacePendingRoute(nil) }
        let destination = await requestAdmittedRoute(route, origin: origin, request: request)
        if !isNavigating, acceptedPresentationRequest === request {
            // A replacement may end after taking down a global without
            // inserting a successor in its slot.
            await dismissInactiveBranchModal()
        }
        return destination.flatMap { $0.belongs(to: tree) ? $0 : nil }
    }

    func waitForNavigation(_ route: any Route, origin: RouteRequestOrigin) async -> Bool {
        let request = PendingNavigation.Request(route: route)
        return await withTaskCancellationHandler {
            defer {
                if pendingRoute?.request === request { pendingRoute = nil }
            }
            repeat {
                let ready = await withCheckedContinuation { continuation in
                    guard !Task.isCancelled else {
                        continuation.resume(returning: false)
                        return
                    }
                    request.continuation = continuation
                    if pendingRoute?.request !== request { replacePendingRoute(.request(request)) }
                }
                // A wake-up does not claim the slot. Another unwind may start
                // or a newer attempt may win before its caller gets its turn.
                guard ready, !Task.isCancelled, pendingRoute?.request === request,
                      navigationSource(origin) != nil else { return false }
            } while isNavigating
            return true
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.pendingRoute?.request === request { self?.replacePendingRoute(nil) }
            }
        }
    }

    func nativeDismissalPlan(for source: RouteScope, retaining landing: RouteScope) -> RouteTree.UnwindPlan {
        RouteTree.UnwindPlan(retaining: [landing], preservingGlobalsAbove: source)
    }

    func nativeHostForSurvivingGlobal(in plan: RouteTree.UnwindPlan) -> RouteScope? {
        guard let global = plan.survivingGlobal, let landing = plan.retainedScopes.first else { return nil }
        if let host = global.presentation?.nativeHost, host.lane === landing.lane,
           landing.ancestry.contains(where: { $0 === host }) { return host }
        return landing.globalModalHost
    }

    func performPresentationDismissalUnwind(for sourceScope: RouteScope) {
        guard let targetScope = sourceScope.previousRouteScope else { return }
        let plan = nativeDismissalPlan(for: sourceScope, retaining: targetScope)
        guard !plan.removedScopes.isEmpty else { return }
        let operation = beginNavigationOperation(plan: plan)
        // Register before scheduling so an overlapping explicit unwind can
        // finish its own commit decision without releasing the shared entry.
        let (delivery, _) = beginUnwindHandlerDelivery(for: sourceScope, payload: nil, in: targetScope,
            removing: operation.removedScopes)
        if delivery == nil { commitNavigationOperation(operation) }
        let generation = sourceScope.nativePresentationGeneration
        Task { @MainActor in
            await performPlannedUnwind(operation, notifying: sourceScope, registeredDelivery: delivery,
                nativeDismissalGeneration: generation, logsCompletion: delivery != nil)
        }
    }

}

extension RouteScope {
    func releaseUnwindHandlerDelivery(_ delivery: UnwindHandlerDelivery) {
        delivery.participants -= 1
        if delivery.participants == 0 { unwindHandlerDeliveries[delivery.key] = nil }
    }
}

private extension RouteScope {
    struct UnwindHandlerMatch {
        let handler: AnyUnwindHandler
        let scope: RouteScope
        let identity: HookDeclarationIdentity
    }

    func firstUnwindHandlerBinding(for routeType: any Route.Type, payload: Any?, in tree: RouteTree,
                                  excluding removed: Set<ObjectIdentifier>) -> DeclarationBinding<UnwindHandlerMatch>? {
        guard tree.routePath(containing: self) != nil else { return nil }
        for currentScope in ancestry {
            if !removed.contains(ObjectIdentifier(currentScope)),
               let binding = currentScope.unwindHandlerBinding(for: routeType, payload: payload, in: tree) {
                guard let declaration = binding.declaration,
                      let handler = declaration.unwindHandler(for: routeType) else { return .conflict }
                return .declared(UnwindHandlerMatch(handler: handler, scope: currentScope, identity: declaration.identity))
            }
        }

        return nil
    }

}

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
    enum UnwindSelection: Equatable {
        case policy(UnwindTarget)
        case routeType(any Route.Type)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.policy(lhs), .policy(rhs)): lhs == rhs
            case let (.routeType(lhs), .routeType(rhs)): ObjectIdentifier(lhs) == ObjectIdentifier(rhs)
            default: false
            }
        }
    }

    func resolveUnwind(_ selection: UnwindSelection, from source: RouteScope) -> RouteScope? {
        guard source.belongs(to: tree) else { return nil }
        let ancestry = source.ancestry
        switch selection {
        case .policy(.current):
            return source.previousRouteScope != nil ? source : nil
        case .policy(.nearestModal):
            guard let modal = ancestry.first(where: { $0.routePresentation?.declaredStyle.isModal == true }) else { return nil }
            return modal
        case let .routeType(type):
            guard let match = ancestry.first(where: {
                $0.route.map { ObjectIdentifier(Swift.type(of: $0)) == ObjectIdentifier(type) } == true
            }) else { return nil }
            return match
        }
    }

    @discardableResult
    func unwindAndWait(_ policy: UnwindTarget, payload: Any? = nil, origin: RouteRequestOrigin? = nil) async -> Bool {
        await unwindAndWait(.policy(policy), payload: payload, origin: origin)
    }

    @discardableResult
    func unwindAndWait(_ selection: UnwindSelection, payload: Any? = nil, origin: RouteRequestOrigin? = nil) async -> Bool {
        #if DEBUG
        guard DepartureLogTrace.id != nil else {
            return await DepartureLogTrace.$id.withValue(DepartureLogTrace.nextID(prefix: "u")) {
                await unwindAndWait(selection, payload: payload, origin: origin)
            }
        }
        #endif
        log.departureDebug(.unwindRequested(target: selection))
        guard let source = navigationSource(origin, reportsMissingBranch: !Task.isCancelled) else {
            if selection == .policy(.current), let payload, let origin, !Task.isCancelled,
               origin.scope?.belongs(to: tree) != true {
                log.departureWarning(.unwindPayloadSourceRemoved(payloadType: type(of: payload)))
            }
            return false
        }
        guard let target = resolveUnwind(selection, from: source) else {
            if selection != .policy(.current) {
                log.departureWarning(.unwindRouteTargetMissing(target: selection))
            }
            return false
        }
        return await unwindPrevious(from: target, payload: payload)
    }

    @discardableResult
    func resetToRoot(payload: Any? = nil, origin: RouteRequestOrigin? = nil) async -> Bool {
        #if DEBUG
        guard DepartureLogTrace.id != nil else {
            return await DepartureLogTrace.$id.withValue(DepartureLogTrace.nextID(prefix: "u")) {
                await resetToRoot(payload: payload, origin: origin)
            }
        }
        #endif
        log.departureDebug(.resetToRootRequested)
        guard let source = navigationSource(origin, reportsMissingBranch: !Task.isCancelled) else { return false }
        return await unwind(tree.rootUnwindPlan(), from: source, payload: payload)
    }

    @discardableResult
    func unwindPrevious(from source: RouteScope, payload: Any? = nil) async -> Bool {
        log.departureDebug(.unwindPreviousRequested)
        guard let landing = source.previousRouteScope else { return false }
        return await unwind(.init(retaining: [landing]), from: source, payload: payload)
    }

    private func unwind(_ plan: RouteTree.UnwindPlan, from source: RouteScope, payload: Any?) async -> Bool {
        guard !Task.isCancelled, source.belongs(to: tree) else { return false }
        guard !plan.removedScopes.isEmpty, let retained = plan.retainedScopes.first else {
            log.departureDebug(.unwindSkippedNoRoute)
            return false
        }
        log.departureDebug(.unwindAccepted(keepThrough: retained, removing: plan.removedScopes.count))
        let dismissal = beginDismissal(plan, from: source, payload: payload)
        return await completeDismissal(dismissal)
    }

    func performPresentationDismissalUnwind(for source: RouteScope) {
        guard source.belongs(to: tree), let landing = source.previousRouteScope else { return }
        let plan = nativeDismissalPlan(for: source, retaining: landing)
        let dismissal = beginDismissal(plan, from: source, payload: nil)
        Task { await completeDismissal(dismissal) }
    }

    private struct Dismissal {
        let operation: NavigationOperation
        let source: RouteScope
        let delivery: RouteScope.UnwindHandlerDelivery?
        let nativeGeneration: Int?
    }

    /// Register synchronously so overlapping commands share one handler entry.
    /// SwiftUI expects a handler-free dismissal to commit before returning.
    private func beginDismissal(_ plan: RouteTree.UnwindPlan, from source: RouteScope, payload: Any?) -> Dismissal {
        let operation = beginNavigationOperation(plan: plan)
        // A reset can retain several branches. Notify only the source's landing scope.
        let landing = source.ancestry.first { ancestor in
            plan.retainedScopes.contains { $0 === ancestor }
        }
        let (delivery, warning) = beginUnwindHandlerDelivery(for: source, payload: payload,
            in: landing, removing: plan.removedScopes)
        let generation: Int? = if case .nativeDismissal = plan.reason { source.nativePresentationGeneration } else { nil }
        if delivery == nil {
            commitNavigationOperation(operation)
            if let warning, !source.belongs(to: tree) { log.departureWarning(warning) }
        }
        return Dismissal(operation: operation, source: source, delivery: delivery, nativeGeneration: generation)
    }

    @discardableResult
    private func completeDismissal(_ dismissal: Dismissal) async -> Bool {
        if let delivery = dismissal.delivery, !(await commitAfterEntry(delivery, for: dismissal)) {
            finishNavigationOperation(dismissal.operation)
            return false
        }
        await completeRemoval(dismissal.operation)
        if dismissal.nativeGeneration == nil || dismissal.delivery != nil {
            log.departureDebug(.unwindCompleted(path: tree.currentRoutePath.departureDebugPathDescription))
        }
        return true
    }

    private func commitAfterEntry(_ delivery: RouteScope.UnwindHandlerDelivery, for dismissal: Dismissal) async -> Bool {
        let source = dismissal.source
        defer { source.releaseUnwindHandlerDelivery(delivery) }
        await delivery.entry.value
        guard source.belongs(to: tree) else { return false }
        if let generation = dismissal.nativeGeneration {
            // The native callback may outlive its host. Replan against the live
            // occurrence so any global above the departing view survives.
            guard source.nativePresentationGeneration == generation, let landing = source.previousRouteScope else { return false }
            commitNavigationOperation(dismissal.operation, updatedUnwindPlan: nativeDismissalPlan(for: source, retaining: landing))
        } else {
            guard !Task.isCancelled else { return false }
            commitNavigationOperation(dismissal.operation)
        }
        return true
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
        guard belongs(to: tree) else { return nil }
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

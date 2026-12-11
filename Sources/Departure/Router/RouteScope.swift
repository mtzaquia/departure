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
import Observation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@Observable
final class RouteScope: Identifiable {
    final class UnwindHandlerDelivery {
        struct Key: Hashable {
            let receiver: ObjectIdentifier
            let hook: HookDeclarationIdentity
        }

        let key: Key
        let entry: Task<Void, Never>
        var participants = 1

        init(key: Key, entry: Task<Void, Never>) {
            self.key = key
            self.entry = entry
        }
    }

    @ObservationIgnored var id: AnyHashable

    @ObservationIgnored let route: (any Route)?
    @ObservationIgnored weak var parent: RouteScope?

    @ObservationIgnored var branchID: AnyHashable?
    @ObservationIgnored private(set) var definitions: RouteDefinitions
    @ObservationIgnored var branchContainer: BranchContainerState?
    @ObservationIgnored var branchScopes = OrderedStorage<AnyHashable, RouteScope>()
    @ObservationIgnored var isPendingBranchDismissal = false

    // Physical facts belong to the scope; current projections are derived from them.
    private struct Host {
        private struct Anchor { weak var view: PlatformView? }
        let id: UUID
        private let anchor: Anchor?
        var view: PlatformView? { anchor?.view }
        var isAvailable: Bool { anchor.map { $0.view?.window != nil } ?? true }
        init(id: UUID, view: PlatformView?) {
            self.id = id
            anchor = view.map { Anchor(view: $0) }
        }
    }
    private struct RoutingHost {
        let automatic: Bool
        let selection: AnyRouteBranchSelection?
    }
    private struct WeakAttachment { weak var value: RouteScopeAttachment? }
    private struct WeakReadiness { weak var value: RouteScopeReadiness? }
    private struct WeakNativePresentation { weak var value: NativePresentationLifetime? }
    private enum PresentationCompletion {
        case host
        case native(WeakNativePresentation)
    }
    @ObservationIgnored private var presentationCompletion: PresentationCompletion = .host
    @ObservationIgnored private(set) var nativePresentationGeneration = 0
    @ObservationIgnored private var host: Host?
    @ObservationIgnored private var routingHosts = OrderedStorage<RoutePresentationHostID, RoutingHost>()
    @ObservationIgnored private var hookSources: [AnyHashable: [AnyHookDeclaration]] = [:]
    @ObservationIgnored var unwindHandlerDeliveries: [UnwindHandlerDelivery.Key: UnwindHandlerDelivery] = [:]
    @ObservationIgnored private var attachments: [WeakAttachment] = []
    @ObservationIgnored private var readinessWaits: [WeakReadiness] = []
    @ObservationIgnored private(set) var hasEverInstalled = false

    @ObservationIgnored lazy var path = RoutePath(owner: self)
    @ObservationIgnored private(set) weak var owningPath: RoutePath?
    @ObservationIgnored private(set) weak var previousRouteScope: RouteScope?
    @ObservationIgnored weak var anchorTree: RouteTree?
    @ObservationIgnored private lazy var ownedLane = RouteLane(owner: self)
    private(set) var continuation: RouteScope?

    @ObservationIgnored private(set) var presentation: RouteScopePresentation?

    var isInstalledInView: Bool {
        access(keyPath: \.isInstalledInView)
        return host != nil
    }
    var isAvailableForPresentation: Bool {
        access(keyPath: \.isAvailableForPresentation)
        guard let host else { return false }
        // Model-only hosts have no anchor; a destroyed native anchor remains unavailable.
        return host.isAvailable
    }

    /// AppKit dismissal also ends descendants whose managed hosts remain cached.
    var isAwaitingPresentationEnd: Bool {
        isAwaitingOwnPresentationEnd
            && !nativePresentationAncestors.contains { !$0.isAwaitingOwnPresentationEnd }
    }

    private var isAwaitingOwnPresentationEnd: Bool {
        switch presentationCompletion {
        case .host: isInstalledInView
        case .native(let owner): owner.value?.presentation?.scope === self
        }
    }

    private var nativePresentationAncestors: [RouteScope] {
        #if canImport(AppKit)
        // AppKit can cache a sheet's managed hosts after native dismissal.
        return ancestry.dropFirst().filter {
            if case .native = $0.presentationCompletion { return true }
            return false
        }
        #else
        // UIKit needs each managed controller's teardown before reusing its stack.
        return []
        #endif
    }

    func trackNativePresentation(_ owner: NativePresentationLifetime) {
        presentationCompletion = .native(WeakNativePresentation(value: owner))
    }
    func nativePresentationDidEnd() { checkReadiness() }
    func isNativePresentationOwned(by owner: NativePresentationLifetime) -> Bool {
        if case .native(let current) = presentationCompletion { return current.value === owner }
        return false
    }

    func endNativePresentationForRehosting() {
        nativePresentationGeneration += 1
        if case .native(let owner) = presentationCompletion {
            presentationCompletion = .native(WeakNativePresentation(value: nil))
            owner.value?.beginDismissal(of: ObjectIdentifier(self))
            checkReadiness()
        }
    }

    var hostID: UUID? { host?.id }

    var presentationOrigin: RouteScope? {
        presentation?.origin
    }

    var presentationDeclaration: AnyRouteDeclaration? {
        presentation?.declaration
    }

    init(id: AnyHashable, route: (any Route)?, parent: RouteScope? = nil, definitions: RouteDefinitions = .empty) {
        self.route = route
        self.parent = parent
        self.id = id
        self.definitions = definitions
        useDefinitions(definitions)
    }

    /// Installs the owner's compiled map before any views mount.
    func useDefinitions(_ definitions: RouteDefinitions) {
        self.definitions = definitions
        switch definitions.scopeID {
        case .declared(let id): self.id = id
        case .conflict: self.id = UUID()
        case nil: break
        }
        guard let container = definitions.branchContainer?.declaration else { return }
        for branch in container.branches.keys where branchScopes[branch] == nil {
            guard let definition = container.branches[branch]?.declaration else { continue }
            let scope = RouteScope(id: branch, route: nil, parent: self, definitions: definition)
            scope.branchID = branch
            branchScopes[branch] = scope
            if branchContainer == nil {
                branchContainer = BranchContainerState(selectedBranch: branch)
            }
        }
    }
}

// MARK: - Derived State

extension RouteScope {
    var currentRoute: (any Route)? {
        route ?? parent?.currentRoute
    }

    var routePresentation: RoutePresentation? {
        presentation.map { RoutePresentation(style: $0.declaration.presentationKind,
            compactAdaptation: $0.declaration.presentation.declaredCompactAdaptation,
            isGlobal: $0.declaration.isGlobal) }
    }

    func attachPresentation(
        to origin: RouteScope,
        declaration: AnyRouteDeclaration
    ) {
        precondition(presentation == nil && owningPath == nil,
                     "A destination's presentation is fixed before it enters navigation state.")
        presentation = RouteScopePresentation(
            origin: origin,
            nativeHost: declaration.isGlobal ? origin.globalModalHost
                : declaration.presentationKind.isModal ? origin.stableModalHost : origin,
            declaration: declaration
        )
    }
}

// MARK: - X/Y/Z Ownership

extension RouteScope {
    var lane: RouteLane {
        if presentationDeclaration?.presentationKind.isModal == true { return ownedLane }
        return previousRouteScope?.lane ?? parent?.lane ?? ownedLane
    }

    var tree: RouteTree? { anchorTree ?? previousRouteScope?.tree ?? parent?.tree }
    var routePath: RoutePath { owningPath ?? path }
    var pathDepth: Int { previousRouteScope.map { $0.pathDepth + 1 } ?? parent?.pathDepth ?? 0 }
    var previousScopeInTree: RouteScope? { previousRouteScope ?? parent }

    // Includes this scope and follows X/Z ancestry within its tree, including outgoing trees.
    var ancestry: some Sequence<RouteScope> {
        sequence(first: self) { $0.previousScopeInTree }
    }

    func belongs(to tree: RouteTree) -> Bool {
        if self === tree.root { return anchorTree === tree }
        if let branchID, let parent {
            return parent.branchScopes[branchID] === self && parent.belongs(to: tree)
        }
        guard owningPath != nil, let previousRouteScope,
              previousRouteScope.belongs(to: tree) else { return false }
        return previousRouteScope.continuation === self
    }

    func next(in path: RoutePath) -> RouteScope? {
        if let continuation, continuation.owningPath === path { return continuation }
        return nil
    }

    func append(_ scope: RouteScope, in path: RoutePath) {
        precondition(path === path.owner?.path, "Each root or branch has one canonical X path.")
        precondition(scope !== self && scope.anchorTree == nil && scope.branchID == nil,
                     "Only a destination instance can extend an X path.")
        precondition(scope.owningPath == nil, "A route instance has exactly one owning path.")
        precondition(next(in: path) == nil, "Append begins at the end of its X path.")
        let isModal = scope.presentationDeclaration?.presentationKind.isModal == true
        precondition(continuation == nil && (!isModal || lane.modal == nil),
                     "The owning X continuation or Y modal slot must be vacant.")
        scope.previousRouteScope = self
        scope.owningPath = path
        continuation = scope
        if isModal { lane.present(scope) }
    }

    func removeContinuation(in path: RoutePath) {
        if continuation?.owningPath === path { continuation = nil }
    }

    /// Reconnect a detached global and its entire continuation without replacing any destination.
    func reattachGlobal(after landing: RouteScope, hostedBy host: RouteScope) {
        guard let declaration = presentationDeclaration, let oldPath = owningPath else { return }
        let suffix = sequence(first: self) { $0.next(in: oldPath) }
        let newPath = landing.routePath
        // The continuation still uses its old path while we discover it.
        for scope in Array(suffix) { scope.owningPath = newPath }
        previousRouteScope = landing
        presentation = RouteScopePresentation(origin: landing, nativeHost: host, declaration: declaration)
        precondition(landing.continuation == nil)
        landing.continuation = self
        if landing.lane.modal !== self { landing.lane.present(self) }
    }

}

// MARK: - Physical Hosting

extension RouteScope {
    enum Ownership: Equatable { case pending, managed, unmanaged }

    @discardableResult
    func attachHost(_ view: PlatformView?, id: UUID) -> Bool {
        let becameReady = host == nil
        withMutation(keyPath: \.isAvailableForPresentation) {
            if becameReady {
                withMutation(keyPath: \.isInstalledInView) { host = Host(id: id, view: view) }
                hasEverInstalled = true
            } else {
                host = Host(id: id, view: view)
            }
        }
        reconcileAttachments()
        checkReadiness()
        return becameReady
    }

    @discardableResult
    func detachHost(id: UUID) -> Bool {
        guard host?.id == id else { return false }
        withMutation(keyPath: \.isAvailableForPresentation) {
            withMutation(keyPath: \.isInstalledInView) { host = nil }
        }
        reconcileAttachments()
        checkReadiness()
        return true
    }

    func hostAvailabilityDidChange(id: UUID) {
        guard host?.id == id else { return }
        withMutation(keyPath: \.isAvailableForPresentation) {}
        reconcileAttachments()
        checkReadiness()
    }

    var presentationHostID: RoutePresentationHostID? {
        access(keyPath: \.presentationHostID)
        return selectedHost(in: routingHosts)
    }

    func presentationStyles(hostedBy id: RoutePresentationHostID, automaticPushIsReady: Bool) -> Set<RoutePresentationKind> {
        guard presentationHostID == id else { return [] }
        let globals = tree?.root.definitions.globals
        var styles = definitions.presentationStyles.union(globals?.presentationStyles ?? [])
        if globals != nil, branchContainer != nil, !isConcurrent {
            // A branch sheet can become the native presenter of a global.
            styles.formUnion([.sheet, .cover(.slide), .cover(.fade)])
        }
        if routingHosts[id]?.automatic == true && !automaticPushIsReady { styles.remove(.push) }
        return styles
    }

#if DEBUG
    enum PresentationHostKind: String {
        case automatic, explicit, missing, conflict
    }

    var presentationHostKind: PresentationHostKind {
        switch presentationHostBinding(in: routingHosts) {
        case .declared(let id)?:
            routingHosts[id]?.automatic == true ? .automatic : .explicit
        case .conflict?:
            .conflict
        case nil:
            .missing
        }
    }
#endif

    private func selectedHost(in hosts: OrderedStorage<RoutePresentationHostID, RoutingHost>) -> RoutePresentationHostID? {
        presentationHostBinding(in: hosts)?.declaration
    }

    private func presentationHostBinding(in hosts: OrderedStorage<RoutePresentationHostID, RoutingHost>) -> DeclarationBinding<RoutePresentationHostID>? {
        let explicit = hosts.keys.filter { hosts[$0]?.automatic == false }
        let candidates = explicit.isEmpty ? hosts.keys : explicit
        guard let first = candidates.first else { return nil }
        return candidates.count == 1 ? .declared(first) : .conflict
    }

    var hasConflictingPresentationHosts: Bool {
        if case .conflict? = presentationHostBinding(in: routingHosts) { return true }
        return false
    }

    func bindRoutingHost(_ id: RoutePresentationHostID, automatic: Bool, selection: AnyRouteBranchSelection? = nil) {
        var hosts = routingHosts
        hosts[id] = RoutingHost(automatic: automatic, selection: selection)
        updateRoutingHosts(hosts)
    }

    func unbindRoutingHost(_ id: RoutePresentationHostID) {
        var hosts = routingHosts
        hosts[id] = nil
        updateRoutingHosts(hosts)
    }

    private func updateRoutingHosts(_ hosts: OrderedStorage<RoutePresentationHostID, RoutingHost>) {
        let previouslyConflicted = hasConflictingBranchSelection
        let presentationPreviouslyConflicted = hasConflictingPresentationHosts
        if selectedHost(in: hosts) != selectedHost(in: routingHosts) {
            withMutation(keyPath: \.presentationHostID) { routingHosts = hosts }
        } else {
            routingHosts = hosts
        }
        if hasConflictingPresentationHosts && !presentationPreviouslyConflicted {
            log.departureWarning(
                "Scope `\(id)` has conflicting presentation hosts. Keep one explicit `.routing()` "
                    + "or `.routing(branch:)` presentation owner in this scope; use `.routing(branchValue)` "
                    + "to enter another branch scope. Automatic hosts are used only without an explicit owner. "
                    + "Presentation is disabled until one owner remains."
            )
        }
        if hasConflictingBranchSelection && !previouslyConflicted {
            log.departureWarning(
                "Scope `\(id)` has multiple `.routing(branch:)` selection owners. "
                    + "Keep exactly one selection binding on this container; "
                    + "use `.routing(branchValue)` on its branch content. "
                    + "Branch selection is disabled until only one owner remains."
            )
        }
    }

    // Selection ownership is a projection of routing attachments, not another registry.
    var needsBranchSelectionSynchronization: Bool {
        guard branchContainer != nil else { return false }
        return routingHosts.values.lazy.compactMap(\.selection).contains { $0.value() != activeBranch }
    }

    var hasConflictingBranchSelection: Bool {
        routingHosts.values.lazy.compactMap(\.selection).count > 1
    }

    var branchSelection: AnyRouteBranchSelection? {
        let selections = routingHosts.values.compactMap(\.selection)
        return selections.count == 1 ? selections.first : nil
    }

    func branchSelection(ownedBy id: RoutePresentationHostID) -> AnyRouteBranchSelection? {
        guard !hasConflictingBranchSelection else { return nil }
        return routingHosts[id]?.selection
    }

    func restoreBranchSelection() {
        guard branchContainer != nil else { return }
        for selection in routingHosts.values.compactMap(\.selection) where selection.value() != activeBranch {
            _ = selection.setValue(activeBranch)
        }
    }

    // Sources own captured closures. Resolution is derived, so updates and removal
    // cannot leave a second cache or an implicit mount-order winner behind.
    private var hookBindings: [HookDeclarationIdentity: DeclarationBinding<AnyHookDeclaration>] {
        var bindings: [HookDeclarationIdentity: DeclarationBinding<AnyHookDeclaration>] = [:]
        for declarations in hookSources.values {
            for declaration in declarations {
                let identity = declaration.identity
                bindings[identity] = bindings[identity] == nil ? .declared(declaration) : .conflict
            }
        }
        return bindings
    }

    func hookBinding(for identity: HookDeclarationIdentity, in tree: RouteTree) -> DeclarationBinding<AnyHookDeclaration>? {
        guard tree.routePath(containing: self) != nil else { return nil }
        return hookBindings[identity]
    }

    func installHookDeclarations(sourceID: AnyHashable = "default", hookDeclarations: [AnyHookDeclaration]) {
        let previous = hookBindings
        hookSources[sourceID] = hookDeclarations
        let updated = hookBindings
        for (identity, binding) in updated {
            guard case .conflict = binding else { continue }
            if case .conflict? = previous[identity] { continue }
            let description = hookSources.values.joined().first { $0.identity == identity }?.description ?? "\(identity)"
            log.departureWarning(
                "Conflicting hook declarations for `\(description)` in scope `\(id)`; "
                    + "the hook is disabled until only one declaration remains."
            )
        }
    }

    func uninstallHookDeclarations(sourceID: AnyHashable) { hookSources[sourceID] = nil }

    func unwindHandlerBinding(for routeType: any Route.Type, payload: Any?, in tree: RouteTree) -> DeclarationBinding<AnyHookDeclaration>? {
        guard tree.routePath(containing: self) != nil else { return nil }
        let bindings = hookBindings
        let exact = HookDeclarationIdentity.unwindHandler(ObjectIdentifier(routeType),
            payload: payload.map { ObjectIdentifier(type(of: $0)) })
        if let binding = bindings[exact] { return binding }
        guard payload != nil else { return nil }

        let compatible = Set(hookSources.values.joined().compactMap { declaration -> HookDeclarationIdentity? in
            guard let handler = declaration.unwindHandler(for: routeType),
                  handler.payloadType != nil, handler.acceptsPayload(payload) else { return nil }
            return declaration.identity
        })
        guard let identity = compatible.first else { return nil }
        guard compatible.count == 1 else {
            log.departureWarning(
                "Multiple payload types accept the unwind of `\(String(reflecting: routeType))` "
                    + "in scope `\(id)`; no handler was selected. Declare a handler for the exact payload type."
            )
            return .conflict
        }
        return bindings[identity]
    }

    func ownership(of view: PlatformView) -> Ownership {
        guard let managedView = host?.view, let managedWindow = managedView.window else { return .pending }
        if let window = view.window, window !== managedWindow { return .unmanaged }
        #if canImport(UIKit)
        guard let managedController = managedView.departureViewController,
              let candidateController = view.departureViewController else { return .pending }
        let managedRoot = managedController.departurePresentationRoot
        let candidateRoot = candidateController.departurePresentationRoot
        if candidateRoot !== managedRoot && candidateRoot.presentingViewController != nil { return .unmanaged }
        #endif
        return view.window == nil ? .pending : .managed
    }

    func observe(_ attachment: RouteScopeAttachment) {
        attachments.removeAll { $0.value == nil }
        if !attachments.contains(where: { $0.value === attachment }) { attachments.append(.init(value: attachment)) }
    }

    func stopObserving(_ attachment: RouteScopeAttachment) {
        attachments.removeAll { $0.value == nil || $0.value === attachment }
    }

    private func reconcileAttachments() {
        attachments.removeAll { $0.value == nil }
        for attachment in attachments { attachment.value?.reconcile() }
    }

    func observeReadiness(_ readiness: RouteScopeReadiness) {
        readinessWaits.removeAll { $0.value?.isPending != true }
        readinessWaits.append(WeakReadiness(value: readiness))
    }

    private func checkReadiness() {
        readinessWaits.removeAll { $0.value?.isPending != true }
        for waiter in readinessWaits { waiter.value?.checkReadiness() }
    }

    @discardableResult
    func waitUntilInstalled(in engine: RouterEngine? = nil) async -> Bool {
        let eligible: (() -> Bool)? = engine.map { engine in { self.belongs(to: engine.tree) } }
        return await RouteScopeReadiness.wait(in: self, while: eligible) { engine == nil ? self.isInstalledInView : self.isAvailableForPresentation }
    }

    @discardableResult
    func waitUntilPresentationEnded() async -> Bool {
        // A child pop can already be waiting when an enclosing native modal is dismissed.
        // Keep those completion sources observable after the outgoing graph is detached.
        let ancestors = nativePresentationAncestors
        return await RouteScopeReadiness.wait(in: self, observing: ancestors, cancellable: false) {
            !self.isAwaitingOwnPresentationEnd || ancestors.contains { !$0.isAwaitingOwnPresentationEnd }
        }
    }

}

#if canImport(UIKit)
private extension UIView {
    var departureViewController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

private extension UIViewController {
    var departurePresentationRoot: UIViewController {
        var controller: UIViewController? = self
        var root = self
        while let current = controller {
            root = current
            controller = current.parent
        }
        return root
    }
}
#endif

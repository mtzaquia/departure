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

/// A root, branch or destination in the navigation tree. Its identity and path
/// survive view replacement. Only live edges determine membership.
@Observable
final class RouteScope: Identifiable {
    @ObservationIgnored var id: AnyHashable

    @ObservationIgnored let route: (any Route)?
    @ObservationIgnored private(set) weak var predecessor: RouteScope?
    @ObservationIgnored private(set) var branchID: AnyHashable?
    @ObservationIgnored private(set) var definitions: RouteDefinitions
    private(set) var activeBranch: AnyHashable?
    @ObservationIgnored private(set) var branchScopes = OrderedStorage<AnyHashable, RouteScope>()
    @ObservationIgnored var isPendingBranchDismissal = false

    @ObservationIgnored private lazy var ownedPath = RoutePath(owner: self)
    @ObservationIgnored weak var anchorTree: RouteTree?
    @ObservationIgnored private weak var presentedModal: RouteScope?
    private(set) var continuation: RouteScope?

    @ObservationIgnored private(set) var presentation: RouteScopePresentation?

    @ObservationIgnored private(set) lazy var lifecycle = RouteLifecycle()
    @ObservationIgnored var hooks = RouteHooks()

    // Publish only the selected presentation host. Refreshing a binding on the same
    // modifier must not invalidate SwiftUI's presentation hierarchy.
    @ObservationIgnored private(set) var routingHosts = OrderedStorage<RouteScopeAttachment.ID, RoutingHost>()
    private(set) var presentationHost: RoutingHost.Owner = .missing

    var presentationOrigin: RouteScope? {
        presentation?.origin
    }

    var presentationDeclaration: AnyRouteDeclaration? {
        presentation?.declaration
    }

    init(id: AnyHashable, route: (any Route)?, definitions: RouteDefinitions = .empty) {
        self.route = route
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
            setBranch(RouteScope(id: branch, route: nil, definitions: definition), for: branch)
            if activeBranch == nil { activeBranch = branch }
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
        precondition(presentation == nil && predecessor == nil,
                     "A destination's presentation is fixed before it enters navigation state.")
        presentation = RouteScopePresentation(
            origin: origin,
            nativeHost: declaration.isGlobal ? origin.globalModalHost
                : declaration.presentationKind.isModal ? origin.stableModalHost : origin,
            declaration: declaration
        )
    }
}

// MARK: - Navigation tree

extension RouteScope {
    // Every edge has one weak backlink. A branch starts a path, a destination continues one.
    var parent: RouteScope? { branchID == nil ? nil : predecessor }
    var previousRouteScope: RouteScope? { branchID == nil ? predecessor : nil }
    var ancestry: some Sequence<RouteScope> { sequence(first: self) { $0.predecessor } }
    var tree: RouteTree? { anchorTree ?? predecessor?.tree }

    var path: RoutePath {
        var root = self
        while let previous = root.previousRouteScope { root = previous }
        return root.ownedPath
    }

    // Outgoing views keep their ancestry. Only edges still owned by the root are live.
    func belongs(to tree: RouteTree) -> Bool {
        var scope = self
        while let owner = scope.predecessor {
            if let branch = scope.branchID {
                guard owner.branchScopes[branch] === scope else { return false }
            } else if owner.continuation !== scope { return false }
            scope = owner
        }
        return scope === tree.root
    }

    func setBranch(_ scope: RouteScope?, for branch: AnyHashable) {
        if let scope {
            precondition(scope !== self && scope.anchorTree == nil && scope.route == nil)
            precondition(scope.predecessor == nil || scope.parent === self && scope.branchID == branch)
        }
        branchScopes[branch]?.predecessor = nil
        scope?.branchID = branch
        scope?.predecessor = self
        branchScopes[branch] = scope
    }

    // Branches and pushes share the closest enclosing modal's slot, or the app root's.
    var modalRoot: RouteScope {
        var root = self
        while root.presentationDeclaration?.presentationKind.isModal != true, let previous = root.predecessor {
            root = previous
        }
        return root
    }

    var modal: RouteScope? {
        let root = modalRoot
        // Observing a search through every branch would invalidate readers on unrelated pushes.
        root.access(keyPath: \.modal)
        guard let modal = root.presentedModal, let tree = root.tree, modal.belongs(to: tree),
              modal.previousRouteScope?.modalRoot === root else { return nil }
        return modal
    }

    func append(_ scope: RouteScope) {
        precondition(scope.predecessor == nil && scope.anchorTree == nil && scope.branchID == nil)
        connect(scope)
    }

    private func connect(_ scope: RouteScope) {
        precondition(scope !== self && continuation == nil)
        let modalOwner = scope.presentationDeclaration?.presentationKind.isModal == true ? modalRoot : nil
        precondition(modalOwner?.modal == nil, "A modal already occupies this level.")
        scope.predecessor = self
        continuation = scope
        if let modalOwner {
            modalOwner.withMutation(keyPath: \.modal) { modalOwner.presentedModal = scope }
        }
    }

    func removeContinuation() { continuation = nil }

    /// The entire surviving subtree follows the new predecessor, including nested branches.
    func reattachGlobal(after landing: RouteScope, hostedBy host: RouteScope) {
        guard let declaration = presentationDeclaration, declaration.isGlobal else { return }
        precondition(previousRouteScope?.continuation !== self)
        presentation = RouteScopePresentation(origin: landing, nativeHost: host, declaration: declaration)
        landing.connect(self)
    }

    // MARK: - Branch selection

    @discardableResult
    func setActiveBranch(_ branch: AnyHashable, writesBinding: Bool = true) -> Bool {
        guard !hasConflictingBranchSelection else { return false }
        if writesBinding, let selection = branchSelection, !selection.setValue(branch) { return false }
        if activeBranch != branch { activeBranch = branch }
        return true
    }

    func setRoutingHost(_ host: RoutingHost?, for hostID: RouteScopeAttachment.ID) {
        let hadPresentationConflict = hasConflictingPresentationHosts
        let hadSelectionConflict = hasConflictingBranchSelection
        routingHosts[hostID] = host
        presentationHost = RoutingHost.Owner(routingHosts)
        if hasConflictingPresentationHosts && !hadPresentationConflict {
            log.departureWarning(
                "Scope `\(id)` has conflicting presentation hosts. Keep one explicit `.routing()` "
                    + "or `.routing(branch:)` presentation owner in this scope; use `.routing(branchValue)` "
                    + "to enter another branch scope. Automatic hosts are used only without an explicit owner. "
                    + "Presentation is disabled until one owner remains."
            )
        }
        if hasConflictingBranchSelection && !hadSelectionConflict {
            log.departureWarning(
                "Scope `\(id)` has multiple `.routing(branch:)` selection owners. "
                    + "Keep exactly one selection binding on this container; "
                    + "use `.routing(branchValue)` on its branch content. "
                    + "Branch selection is disabled until only one owner remains."
            )
        }
    }
}

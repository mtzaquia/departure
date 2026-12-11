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

public extension View {
    /// Connects presentation at this view to the current mapped scope.
    ///
    /// When the scope creates a `NavigationStack`, apply this modifier to its
    /// root content inside the stack: `NavigationStack { RootView().routing() }`.
    /// A pushed destination already in a stack can use its automatic host.
    func routing() -> some View { modifier(RoutingModifier()) }

    /// Connects a branch's content to its predefined scope.
    /// When the branch is missing, the content inherits the parent scope and a warning is emitted.
    func routing<Branch: Hashable & Sendable>(_ branch: Branch) -> some View {
        modifier(BranchRoutingModifier(branch: AnyHashable(branch)))
    }

    /// Connects a branch container's presentation and selection to its mapped scope.
    /// Use exactly one selection binding per container. Its `Branch` values must
    /// be representable by the binding's selection type.
    func routing<Selection: Hashable & Sendable>(branch selection: Binding<Selection>) -> some View {
        modifier(RoutingModifier(selection: AnyRouteBranchSelection(selection)))
    }
}

extension View {
    func routingAutomatically(nativePresentation: NativePresentationLifetime? = nil) -> some View {
        modifier(RoutingModifier(automatic: true, nativePresentation: nativePresentation))
    }
}

private struct RoutingModifier: ViewModifier {
    @RouterEnvironment private var router
    @Environment(\.routeScope) private var scope
    var automatic = false
    var selection: AnyRouteBranchSelection?
    weak var nativePresentation: NativePresentationLifetime?
    @State private var hostID = RoutePresentationHostID()
    @State private var attachment = RouteScopeAttachment(kind: .routing)
    @State private var automaticPushHost = AutomaticPushHost()

    func body(content: Content) -> some View {
        let pushHostIdentity = scope?.branchID.map {
            router.ios17NavigationStackPushWorkaround?.pushHostIdentity(for: $0, in: scope?.parent, router: router) ?? true
        } ?? true
        let styles = scope?.presentationStyles(hostedBy: hostID,
            automaticPushIsReady: automaticPushHost.placement == .insideStack) ?? []
        let unhostedPush = automatic && automaticPushHost.placement == .outsideStack
            ? scope.flatMap { router.routePresentation(from: $0, matching: .push, hostedBy: hostID) } : nil
        content
            .modifier(ReplacePresentationStyleModifier(presentationHostID: hostID, isEnabled: styles.contains(.replace)))
            .background {
                Color.clear.frame(width: 0, height: 0)
                    .routePresentationStyleModifiers(for: styles, hostedBy: hostID, pushHostIdentity: pushHostIdentity)
            }
            .onLifecycleEvent { view, id, event in
                if automatic { automaticPushHost.handle(event, id: id, view: view) }
                if automatic, let scope {
                    // Keep the shared anchor at the outer routing boundary: modal creation
                    // must not wait for nested navigation backgrounds to materialize.
                    router.handleHostEvent(event, scope: scope, view: view, id: id)
                    nativePresentation?.handleDestinationEvent(event, of: ObjectIdentifier(scope))
                }
                attachment.handle(event, id: id, target: scope, view: view,
                    apply: { scope in
                        scope.bindRoutingHost(hostID, automatic: automatic, selection: selection)
                        reconcileSelection(in: scope)
                    }, remove: { scope in
                        scope.unbindRoutingHost(hostID)
                        reconcileSelection(in: scope, restoring: true)
                    })
            }
            .onChange(of: selection?.value(), initial: true) { _, _ in
                guard let scope else { return }
                reconcileSelection(in: scope, deferred: false)
            }
            .onChange(of: unhostedPush?.id, initial: true) { _, id in
                guard id != nil else { return }
                log.departureWarning(.pushHostOutsideNavigationStack)
            }
    }

    private func reconcileSelection(in scope: RouteScope, restoring: Bool = false, deferred: Bool = true) {
        guard selection != nil, scope.needsBranchSelectionSynchronization else { return }
        let router = router, owner = hostID
        if !deferred {
            router.synchronizeBranchSelection(ownedBy: owner, in: scope, restoring: restoring)
            return
        }
        // Native updates can be inside SwiftUI's transaction; reconcile the live
        // registration after leaving that callback, without retaining a departed host.
        Task { @MainActor [weak router, weak scope] in
            guard let router, let scope, scope.needsBranchSelectionSynchronization else { return }
            router.synchronizeBranchSelection(ownedBy: owner, in: scope, restoring: restoring)
        }
    }
}

private struct BranchRoutingModifier: ViewModifier {
    private struct MissingBranch: Equatable {
        let parentID: ObjectIdentifier
        let value: AnyHashable
    }

    let branch: AnyHashable
    @RouterEnvironment private var router
    @Environment(\.routeScope) private var parent

    func body(content: Content) -> some View {
        if let scope = parent?.branchScopes[branch] {
            content
                .routingAutomatically()
                .routeScopeEnvironment(scope, router: router)
        } else {
            let missing = parent.map { MissingBranch(parentID: ObjectIdentifier($0), value: branch) }
            content.onChange(of: missing, initial: true) { _, missing in
                guard let missing, let parent, ObjectIdentifier(parent) == missing.parentID,
                      let tree = parent.tree, parent.belongs(to: tree),
                      parent.branchScopes[missing.value] == nil else { return }
                log.departureWarning(.branchRoutingTargetMissing(branch: missing.value, parent: parent))
            }
        }
    }
}

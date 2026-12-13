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

/// One modifier's registration, bound to the exact scope that accepted it.
/// A missing presentation anchor leaves the registration pending; installing the
/// anchor retries it without relying on SwiftUI to update the child again.
@MainActor
final class RouteScopeAttachment {
    enum Kind: String {
        case hooks = ".hooks"
        case routing = ".routing"
    }

    // Stable across native bridge replacement for the lifetime of the modifier.
    struct ID: Hashable, Sendable { private let value = UUID() }
    let id = ID()
    private let kind: Kind
    private weak var view: PlatformView?
    private var lifecycleID: UUID?
    private struct Registration {
        let scope: RouteScope
        let apply: (RouteScope) -> Void
        let remove: (RouteScope) -> Void
        var installed: Bool
    }
    private var registration: Registration?
    private var warnedScopes = Set<ObjectIdentifier>()

    init(kind: Kind) {
        self.kind = kind
    }

    func update(
        target: RouteScope?,
        view: PlatformView?,
        apply: @escaping (RouteScope) -> Void,
        remove: @escaping (RouteScope) -> Void
    ) {
        let currentView = view ?? self.view
        if registration?.scope !== target {
            detach()
            target?.lifecycle.observe(self)
        }

        self.view = currentView
        guard let target else { return }
        registration = Registration(scope: target, apply: apply, remove: remove, installed: registration?.installed ?? false)
        reconcile()
    }

    func handle(_ event: ViewLifecycleBridge.Event, id: UUID, target: RouteScope?, view: PlatformView?,
                apply: @escaping (RouteScope) -> Void, remove: @escaping (RouteScope) -> Void) {
        switch event {
        case .created:
            // The modifier still owns its registration when SwiftUI recreates an off-window
            // bridge. Creation replaces its identity without admitting a new native host.
            lifecycleID = id
        case .installedInWindow, .updated:
            if case .updated = event, lifecycleID != id { return }
            update(target: target, view: view, apply: apply, remove: remove)
            lifecycleID = id
        case .ended:
            guard lifecycleID == id else { return }
            detach()
        }
    }

    func detach() {
        lifecycleID = nil
        uninstall()
        registration?.scope.lifecycle.stopObserving(self)
        registration = nil
        view = nil
    }

    private func uninstall() {
        guard let registration, registration.installed else { return }
        self.registration?.installed = false
        registration.remove(registration.scope)
    }

    func reconcile() {
        guard let registration, let view else { return }
        let target = registration.scope

        switch target.lifecycle.ownership(of: view) {
        case .pending:
            // Refresh only an exact attachment already admitted by the ownership gate.
            // Window loss prevents new admission, but does not freeze captured consumer data.
            if registration.installed { registration.apply(target) }

        case .managed:
            self.registration?.installed = true
            registration.apply(target)

        case .unmanaged:
            uninstall()
            let scopeID = ObjectIdentifier(target)
            if warnedScopes.insert(scopeID).inserted {
                log.departureWarning(
                    "Ignoring `\(kind.rawValue)` attached outside a Departure-managed view for route scope "
                        + "`\(target.departureDebugDescription)`."
                )
            }
        }
    }
}

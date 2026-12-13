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

final class RouteTree {
    struct PreservedRoutePath {
        let routePath: RoutePath
        let scopes: [RouteScope]
    }

    struct UnwindPlan {
        enum Reason {
            case unwind
            case nativeDismissal(of: RouteScope)
            case presentation
            case branchChange
        }

        let reason: Reason
        let removedScopes: [RouteScope]
        let retainedScopes: [RouteScope]
        let preservedPaths: [PreservedRoutePath]
        let survivingGlobal: RouteScope?

        /// A successor needs the old modal binding cleared immediately.
        var keepsModalBindings: Bool {
            switch reason {
            case .presentation: false
            case .unwind, .nativeDismissal, .branchChange: true
            }
        }

        init(retaining scopes: [RouteScope] = [], reason: Reason = .unwind) {
            self.reason = reason
            // Cutting a continuation removes everything below that edge. A branch
            // rooted at the cut itself survives, so it can still need its own cut.
            let cuts = Set(scopes.map(ObjectIdentifier.init))
            var seen = Set<ObjectIdentifier>()
            retainedScopes = scopes.filter { scope in
                seen.insert(ObjectIdentifier(scope)).inserted && !scope.ancestry.contains { ancestor in
                    guard let previous = ancestor.previousRouteScope else { return false }
                    return cuts.contains(ObjectIdentifier(previous))
                }
            }
            // Descendants leave with their owner. Capture their outgoing paths
            // for snapshots and completion, without adding another tree mutation.
            let outgoingPaths = self.retainedScopes.flatMap { scope in
                let removed = scope.path.scopesRemoved(after: scope)
                return [PreservedRoutePath(routePath: scope.path, scopes: removed)]
                    + removed.flatMap { $0.branchPaths() }.map {
                        PreservedRoutePath(routePath: $0, scopes: $0.scopes)
                    }
            }
            let global: RouteScope?
            if case .nativeDismissal(let source) = reason {
                global = outgoingPaths.lazy.flatMap(\.scopes).first {
                    $0 !== source && $0.presentationDeclaration?.isGlobal == true
                }
            } else {
                global = nil
            }
            survivingGlobal = global
            self.preservedPaths = outgoingPaths.compactMap { path in
                let removed = global.map { global in
                    path.scopes.filter { !$0.ancestry.contains(where: { $0 === global }) }
                } ?? path.scopes
                return removed.isEmpty ? nil : PreservedRoutePath(routePath: path.routePath, scopes: removed)
            }
            self.removedScopes = self.preservedPaths.flatMap(\.scopes)
        }
    }

    let root: RouteScope
    var rootPath: RoutePath { root.path }

    init(root: RouteScope) {
        self.root = root
        precondition(root.anchorTree == nil, "A navigation tree owns its root.")
        root.anchorTree = self
    }

    var currentRouteScope: RouteScope {
        (currentModalScope ?? root).activeLocalScope
    }
    var currentRoutePath: RoutePath { currentRouteScope.path }

    func routePath(containing scope: RouteScope) -> RoutePath? {
        guard scope.belongs(to: self) else { return nil }
        return scope.path
    }

    func activeBranchPaths() -> [RoutePath] {
        rootPath.branchPaths(includingInactive: false)
    }

    var modalStack: [RouteScope] { Self.modalStack(in: root) }

    static func modalStack(in scope: RouteScope) -> [RouteScope] {
        var current = scope
        var stack: [RouteScope] = []
        while let modal = current.modal {
            stack.append(modal)
            current = modal
        }
        return stack
    }

    var currentModalScope: RouteScope? {
        modalStack.last(where: \.participatesInNavigation)
    }

    func rootUnwindPlan() -> UnwindPlan {
        let paths = activeBranchPaths()
        var retained = [root] + paths.compactMap(\.owner)
        var handledPaths = Set(paths.map(ObjectIdentifier.init))
        for modal in modalStack {
            let path = modal.path
            if path.owner?.branchID != nil, handledPaths.insert(ObjectIdentifier(path)).inserted,
               let previous = modal.previousRouteScope {
                retained.append(previous)
            }
        }
        return UnwindPlan(retaining: retained)
    }

    func validateInvariants() {
        precondition(root.anchorTree === self && root.predecessor == nil)
        var seen = Set<ObjectIdentifier>()
        var pending = [root]
        while let scope = pending.popLast() {
            precondition(seen.insert(ObjectIdentifier(scope)).inserted, "A scope must occupy exactly one place.")
            for key in scope.branchScopes.keys {
                guard let branch = scope.branchScopes[key] else { preconditionFailure("Missing branch.") }
                precondition(branch.parent === scope && branch.branchID == key, "Invalid branch ownership.")
                pending.append(branch)
            }
            if let next = scope.continuation {
                precondition(next.previousRouteScope === scope, "Invalid destination ownership.")
                if next.presentationDeclaration?.presentationKind.isModal == true {
                    precondition(scope.modal === next && next.modalRoot === next, "Invalid modal ownership.")
                }
                pending.append(next)
            }
        }
    }
}

extension RouteTree {
    func presentationUnwindPlan(
        after match: RouterEngine.ResolvedRouteTarget,
        retaining equivalent: RouteScope? = nil
    ) -> UnwindPlan {
        var retained: [RouteScope] = []
        if let equivalent {
            retained.append(equivalent)
        } else if !match.declaration.presentationKind.isModal {
            // Crawl back to the presenter. On A → B → C, a push of D declared
            // by B keeps B and removes C, even when C issued the request.
            retained.append(match.presentingScope)
        } else if let previous = match.presentingScope.modal?.previousRouteScope {
            retained.append(previous)
        }
        if match.presentationPath !== match.declaringPath,
           match.declaringScope.continuation?.presentationDeclaration?.isGlobal != true {
            // A global can be hosted by the container while its branch mounts.
            // Navigation on the separate branch path can proceed underneath it.
            retained.append(match.declaringScope)
        }
        return UnwindPlan(retaining: retained, reason: .presentation)
    }
}

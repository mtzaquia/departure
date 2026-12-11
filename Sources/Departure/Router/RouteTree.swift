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
        let removedScopes: [RouteScope]
        let retainedScopes: [RouteScope]
        let preservedPaths: [PreservedRoutePath]
        let survivingGlobal: RouteScope?

        init(retaining scopes: [RouteScope] = [], preservingGlobalsAbove source: RouteScope? = nil) {
            var retained: [RouteScope] = []
            for scope in scopes {
                if let index = retained.firstIndex(where: { $0.routePath === scope.routePath }) {
                    if scope.pathDepth < retained[index].pathDepth { retained[index] = scope }
                } else {
                    retained.append(scope)
                }
            }
            let detachedScopeIDs = Set(retained.flatMap {
                $0.routePath.scopesRemoved(after: $0)
            }.map(ObjectIdentifier.init))
            self.retainedScopes = retained.filter { retainedScope in
                retainedScope.routePath.owner?.ancestry.contains {
                    detachedScopeIDs.contains(ObjectIdentifier($0))
                } != true
            }
            // Descendants leave with their owner. Capture their outgoing paths
            // for snapshots and completion, without adding another tree mutation.
            let outgoingPaths = self.retainedScopes.flatMap { scope in
                let removed = scope.routePath.scopesRemoved(after: scope)
                return [PreservedRoutePath(routePath: scope.routePath, scopes: removed)]
                    + removed.flatMap { $0.branchPaths() }.map {
                        PreservedRoutePath(routePath: $0, scopes: $0.scopes)
                    }
            }
            let global = source.flatMap { source in
                outgoingPaths.lazy.flatMap(\.scopes).first {
                    $0 !== source && $0.presentationDeclaration?.isGlobal == true
                }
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
        guard let modal = currentModalScope else { return root.activeLocalScope }
        return (modal.routePath.last ?? modal).activeLocalScope
    }
    var currentRoutePath: RoutePath { currentRouteScope.routePath }

    func routePath(containing scope: RouteScope) -> RoutePath? {
        guard scope.belongs(to: self) else { return nil }
        return scope.routePath
    }

    func activeBranchPaths() -> [RoutePath] {
        root.branchPaths(includingInactive: false)
    }

    var allRoutePaths: [RoutePath] {
        [rootPath] + root.branchPaths()
    }

    var modalStack: [RouteScope] { Self.modalStack(in: root.lane) }

    static func modalStack(in firstLane: RouteLane) -> [RouteScope] {
        var lane = firstLane
        var stack: [RouteScope] = []
        while let modal = lane.modal {
            stack.append(modal)
            lane = modal.lane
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
        var lane = root.lane
        while let modal = lane.modal {
            if let path = modal.owningPath, path.owner?.branchID != nil,
               handledPaths.insert(ObjectIdentifier(path)).inserted,
               let previous = modal.previousRouteScope {
                retained.append(previous)
            }
            lane = modal.lane
        }
        return UnwindPlan(retaining: retained)
    }

    func validateInvariants() {
        var globallyLocatedScopes = Set<ObjectIdentifier>()

        precondition(
            rootPath.owner === root,
            "A navigation tree's root path must be owned by that tree's root scope."
        )
        precondition(
            globallyLocatedScopes.insert(ObjectIdentifier(root)).inserted,
            "A navigation tree root cannot occupy another structural location."
        )

        for path in allRoutePaths {
            if path !== rootPath {
                guard let branchScope = path.owner,
                      let branchID = branchScope.branchID,
                      let parent = branchScope.parent
                else {
                    preconditionFailure("Every non-root path must be owned by a registered branch scope.")
                }

                precondition(
                    path === branchScope.path,
                    "A branch path must be the path owned by its branch scope."
                )
                precondition(
                    parent.branchScopes[branchID] === branchScope,
                    "A branch scope's parent registration must match its branch identity."
                )
                precondition(
                    globallyLocatedScopes.insert(ObjectIdentifier(branchScope)).inserted,
                    "A branch scope cannot occupy another structural location."
                )
            }

            for scope in path.scopes {
                let scopeID = ObjectIdentifier(scope)
                precondition(
                    globallyLocatedScopes.insert(scopeID).inserted,
                    "A route scope cannot belong to multiple structural locations."
                )
                precondition(
                    scope.owningPath === path,
                    "A route scope's owning path must match the path that contains it."
                )

                guard let declaration = scope.presentationDeclaration,
                      declaration.presentationKind.isModal
                else {
                    continue
                }

                precondition(
                    scope.previousRouteScope?.lane.modal === scope && scope.lane !== scope.previousRouteScope?.lane,
                    "A modal occupies its presenting lane's slot and opens a child lane."
                )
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
            retained.append(match.presentingScope)
        } else if let previous = match.presentingScope.lane.modal?.previousRouteScope {
            retained.append(previous)
        }
        if match.presentationPath !== match.declaringPath,
           match.declaringScope.continuation?.presentationDeclaration?.isGlobal != true {
            // A global can be hosted by the container while its branch mounts.
            // Navigation on the separate branch path can proceed underneath it.
            retained.append(match.declaringScope)
        }
        return UnwindPlan(retaining: retained)
    }
}

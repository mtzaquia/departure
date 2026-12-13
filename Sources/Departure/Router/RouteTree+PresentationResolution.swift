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

extension RouteTree {
    typealias Target = RouterEngine.ResolvedRouteTarget

    func resolvePresentation(
        of route: any Route, from source: RouteScope? = nil, includingBranches: Bool = true
    ) -> DeclarationBinding<Target>? {
        let source = source ?? currentRouteScope
        let type = type(of: route)
        if let global = root.definitions.globals?.routeBinding(for: type) {
            return global.map { plan($0, at: currentRouteScope, strategy: .global) }
        }

        for scope in source.ancestry {
            let strategy: Target.LookupStrategy = scope === root ? .rootDeclarations : .currentPath
            if includingBranches, let selected = scope.selectedBranchScope, source.path === scope.path {
                // A container and its overlays can reach the selected flow.
                // A sibling's router lives on a different path.
                let endpoint = selected.branchEndpoint
                if endpoint !== selected, let binding = endpoint.definitions.routeBinding(for: type) {
                    return binding.map { plan($0, at: endpoint, container: scope, strategy: .selectedBranch) }
                }
                if let binding = selected.definitions.routeBinding(for: type) {
                    return binding.map { plan($0, at: selected, container: scope, strategy: strategy) }
                }
            }
            if let binding = scope.definitions.routeBinding(for: type) {
                return binding.map { plan($0, at: scope, container: scope.parent, strategy: strategy) }
            }
        }

        // A selected entry point wins a tie. Never use declaration order
        // to choose between other branches, or compare their route values.
        guard includingBranches else { return nil }
        for container in source.ancestry where container.activeBranch != nil {
            let strategy: Target.LookupStrategy = container === root ? .rootDeclarations : .currentPath
            if let selected = container.selectedBranchScope, let binding = selected.definitions.routeBinding(for: type) {
                return binding.map { plan($0, at: selected, container: container, strategy: strategy) }
            }
            var candidate: (owner: RouteScope, binding: DeclarationBinding<AnyRouteDeclaration>)?
            for branch in container.branchScopes.values {
                guard let binding = branch.definitions.routeBinding(for: type) else { continue }
                guard candidate == nil else { return .conflict }
                candidate = (branch, binding)
            }
            if let candidate {
                return candidate.binding.map { plan($0, at: candidate.owner, container: container, strategy: strategy) }
            }
        }
        return nil

        func plan(_ declaration: AnyRouteDeclaration, at scope: RouteScope,
                  container: RouteScope? = nil, strategy: Target.LookupStrategy) -> Target {
            func matches(_ visit: RouteScope) -> Bool {
                visit.presentationDeclaration == declaration && visit.route?._isEqual(to: route) == true
            }

            let presenter: RouteScope
            let existing: RouteScope?
            if declaration.isGlobal {
                existing = scope.ancestry.first { matches($0) }
                presenter = existing?.presentationOrigin ?? foregroundPresenter(for: declaration, from: scope)
            } else {
                // The logical presenter owns one push or replacement, and may
                // also own the sheet or cover shared at this modal level.
                presenter = scope
                let child = declaration.presentationKind.isModal ? scope.modal : scope.continuation
                if let child, child.presentationOrigin === scope, matches(child) { existing = child }
                else { existing = nil }
            }
            let action: Target.Action
            if let existing {
                // A captured router may still point to a visit below another screen.
                action = existing === source && existing.continuation == nil ? .keep : .reuse(existing)
            } else {
                action = .insert
            }
            return Target(presentingScope: presenter, declaringScope: container ?? presenter,
                          declaration: declaration, lookupStrategy: strategy, action: action)
        }
    }

    /// Recheck the resolved presenter after a suspension. Crawlback may have
    /// already removed the caller that initiated this presentation.
    func isValidPresentationTarget(_ match: Target) -> Bool {
        guard match.presentingScope.belongs(to: self),
              !match.presentingScope.hasConflictingPresentationHosts else { return false }
        let definitions = match.declaration.isGlobal ? root.definitions.globals : match.presentingScope.definitions
        return definitions?.routeBinding(for: match.declaration.routeType)?.declaration == match.declaration
    }

    private func foregroundPresenter(for declaration: AnyRouteDeclaration, from foreground: RouteScope) -> RouteScope {
        // A new value of the current global replaces it even while it mounts.
        if foreground.presentationDeclaration == declaration, let origin = foreground.presentationOrigin { return origin }
        let mounted = foreground.ancestry.first { scope in
            sequence(first: scope) { $0.presentation?.nativeHost }.contains {
                $0.isAvailableForPresentation && $0.presentationHostID != nil
            }
        }
        guard let mounted else {
            log.departureDebug(.globalRouteWithoutPresentationHost(routeType: declaration.routeType))
            return foreground
        }
        if mounted.presentationDeclaration == declaration, let origin = mounted.presentationOrigin { return origin }
        return mounted
    }
}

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

/// A weak, scope-bound navigation handle supplied by the environment or RouteContext.
/// Captured routers keep their source identity and become inactive when it leaves
/// navigation. Read ``RootRouter/root`` for external entry points or
/// ``RootRouter/current`` to capture the foreground. Consumers control which
/// navigation requests and dismissals their app permits.
public struct Router: Equatable {
    /// A policy shared by ``Router/unwind(_:)`` and ``UnwindRoute``.
    public enum UnwindTarget: Equatable {
        /// Dismisses the captured destination and its descendants.
        /// Returns `false` at the application root or a branch root.
        case current

        /// Dismisses the nearest enclosing sheet or cover, including its pushed descendants.
        /// Includes the current destination and stays within the navigation tree.
        case nearestModal

    }

    private weak var referencedEngine: RouterEngine?
    var engine: RouterEngine? { referencedEngine }
    let origin: RouteRequestOrigin?

    init(engine: RouterEngine) {
        self.init(engine: engine, scope: engine.currentRouteScope)
    }

    init(engine: RouterEngine, scope: RouteScope) {
        self.init(engine: engine, origin: RouteRequestOrigin(scope: scope))
    }

    private init(engine: RouterEngine?, origin: RouteRequestOrigin?) {
        self.referencedEngine = engine
        self.origin = origin
    }

    static let inactive = Router(engine: nil, origin: nil)

    /// Returns a router targeting a named branch of the nearest enclosing container.
    /// External callers can capture an application-root router through ``RootRouter/root``.
    ///
    /// Obtaining the router does not activate the branch. A presentation owned by
    /// the branch activates it through the container's selection binding. A command
    /// targeting a missing branch reports a warning and is rejected.
    /// Route lookup does not fall back to sibling branches when the target has no match.
    /// Branch routers are tied to the owning container rather than the requesting
    /// destination, so they remain usable after that destination is dismissed.
    /// Chained calls address branches nested inside the preceding target.
    /// - Parameter id: The branch value declared by the target container.
    public func branch<ID: Hashable & Sendable>(_ id: ID) -> Router {
        guard let engine else { return .inactive }
        let source = origin ?? RouteRequestOrigin(scope: engine.currentRouteScope)
        guard let target = source.targeting(AnyHashable(id), in: engine.tree) else {
            return .inactive
        }
        return Router(engine: engine, origin: target)
    }

    /// Resolves and presents a route from this router's scope, within the navigation tree.
    ///
    /// Departure searches enclosing scopes automatically. If B declares pushes
    /// for C and D, calling `await router.present(D())` from C takes A → B → C
    /// to A → B → D. The same B stays in place. No explicit unwind is needed.
    ///
    /// Returns after the destination is inserted or reused in routing state, or the
    /// request is dropped, superseded or cancelled. SwiftUI can display the view later.
    /// Cancellation does not undo changes already committed to the tree.
    /// Rejected routes do not activate the targeted branch.
    ///
    /// An equal value can reuse a visit owned by the matched declaration.
    /// A sibling branch exposes its root declarations. Use ``branch(_:)`` to
    /// address its current flow or choose between ambiguous branch roots.
    ///
    /// A routing owner resolves one request at a time, including reroute chains
    /// and global routes. While a resolver is suspended, only the latest waiting
    /// attempt is retained. Resolution runs in the original caller's task.
    ///
    /// A newer request can resolve while an accepted presentation waits for native
    /// teardown or its presenting host. Departure checks source lifetime and route
    /// eligibility again before committing the newer request.
    ///
    /// A newly selected exclusive branch can wait for its presenting host without
    /// a timeout. The wait ends if the host becomes available, the task is cancelled,
    /// a newer presentation supersedes the request, or the target leaves the live tree
    /// or stops participating in its exclusive branch.
    /// - Parameter route: The route to resolve and present.
    public func present(_ route: any Route) async {
        guard let engine else { return }
        await engine.requestRouteWhenReady(route, origin: origin)
    }

    /// Applies an unwind policy from this router's captured scope within the navigation tree.
    ///
    /// Waits for this unwind's native teardown. A buffered presentation waits for all
    /// ongoing unwinds, then continues in its own caller without delaying this return.
    /// - Returns: Whether the request was accepted for a live scope.
    @discardableResult
    public func unwind(_ target: UnwindTarget) async -> Bool {
        guard let engine else { return false }
        return await engine.unwindAndWait(target, origin: origin)
    }

    /// Unwinds from this router's scope, and delivers a payload to a matching handler.
    /// Waits for this unwind's native teardown, independently of any buffered presentation.
    /// - Returns: Whether the request was accepted for a live scope.
    @discardableResult
    public func unwind<Payload>(_ target: UnwindTarget, payload: Payload) async -> Bool {
        guard let engine else { return false }
        return await engine.unwindAndWait(target, payload: payload, origin: origin)
    }

    /// Dismisses the nearest live occurrence of an exact route type and its descendants.
    /// Lookup includes the current destination and stays within the navigation tree.
    /// - Parameter route: The exact route type whose nearest occurrence should be dismissed.
    /// - Returns: Whether a matching scope was found and dismissed, after native teardown.
    @discardableResult
    public func unwind<R: Route>(from route: R.Type) async -> Bool {
        guard let engine else { return false }
        return await engine.unwindAndWait(.routeType(route), origin: origin)
    }

    /// Dismisses the nearest matching route and delivers a payload using the same policy.
    /// - Parameters:
    ///   - route: The exact route type whose nearest occurrence should be dismissed.
    ///   - payload: The value delivered to a matching ``UnwindHandler``.
    /// - Returns: Whether a matching scope was found and dismissed, after native teardown.
    @discardableResult
    public func unwind<R: Route, Payload>(from route: R.Type, payload: Payload) async -> Bool {
        guard let engine else { return false }
        return await engine.unwindAndWait(.routeType(route), payload: payload, origin: origin)
    }

    /// Clears the root path, participating branches and global presentations.
    /// Inactive push history can survive when its container stays in the tree.
    ///
    /// The captured source must be live. Waits for native teardown. If the reset removes
    /// the requesting route, handler lookup starts at its nearest surviving ancestor.
    /// - Returns: Whether the reset was accepted. An empty tree or removed source returns `false`.
    @discardableResult
    public func resetToRoot() async -> Bool {
        guard let engine else { return false }
        return await engine.resetToRoot(origin: origin)
    }

    /// Resets the navigation tree to its root and delivers a payload when the requesting route is removed.
    ///
    /// Retains the application root and uses the same handler lookup as ``Router/resetToRoot()``.
    /// The captured source must remain live until commit. Waits for native teardown.
    /// - Parameter payload: The value delivered to a matching ``UnwindHandler`` for the requesting route.
    /// - Returns: Whether the reset was accepted. An empty tree or removed source returns `false`.
    @discardableResult
    public func resetToRoot<Payload>(payload: Payload) async -> Bool {
        guard let engine else { return false }
        return await engine.resetToRoot(payload: payload, origin: origin)
    }

    /// Dispatches an action through this scope’s interceptor, if present.
    ///
    /// Awaits the initial dispatch. If the action requests a route, Departure
    /// schedules that presentation and at most one retry in a separate task.
    /// Removed scopes reject dispatch, including their interceptors.
    public func perform(_ action: any Action) async {
        guard let engine else { return }
        await engine.performAction(action, origin: origin)
    }

    public static func == (lhs: Router, rhs: Router) -> Bool {
        lhs.engine === rhs.engine && lhs.origin == rhs.origin
    }
}

/// Carries request identity across resolution and navigation readiness waits.
final class RouteRequestOrigin: Equatable {
    enum Resolution {
        case resolved(RouteScope)
        case missingBranch(DepartureWarningEvent)
        case inactive
    }

    weak var scope: RouteScope?
    let scopeID: ObjectIdentifier
    let branches: [AnyHashable]
    private let capturedBranchContainer: Bool

    init(scope: RouteScope, branches: [AnyHashable] = [], capturedBranchContainer: Bool = true) {
        self.scope = scope
        self.scopeID = ObjectIdentifier(scope)
        self.branches = branches
        self.capturedBranchContainer = capturedBranchContainer
    }

    func targeting(_ branch: AnyHashable, in tree: RouteTree?) -> RouteRequestOrigin? {
        guard let scope, let tree, scope.belongs(to: tree) else { return nil }
        if branches.isEmpty {
            let owner = scope.ancestry.first { $0.activeBranch != nil }
            return RouteRequestOrigin(scope: owner ?? scope, branches: [branch], capturedBranchContainer: owner != nil)
        }
        return RouteRequestOrigin(scope: scope, branches: branches + [branch],
            capturedBranchContainer: capturedBranchContainer)
    }

    static func == (lhs: RouteRequestOrigin, rhs: RouteRequestOrigin) -> Bool {
        lhs.scopeID == rhs.scopeID && lhs.branches == rhs.branches
            && lhs.capturedBranchContainer == rhs.capturedBranchContainer
    }
}

extension RouteRequestOrigin {
    func resolve(in tree: RouteTree) -> Resolution {
        guard let scope, scope.belongs(to: tree) else { return .inactive }
        guard let firstBranch = branches.first else { return .resolved(scope) }

        // Branch handles already capture their container at creation. Losing
        // that container must not redirect a stored handle to an ancestor.
        guard capturedBranchContainer, scope.activeBranch != nil else {
            return .missingBranch(.branchContainerMissing(branch: firstBranch, source: scope))
        }
        var container = scope
        for (index, branch) in branches.enumerated() {
            guard let child = container.branchScopes[branch] else {
                return .missingBranch(.branchTargetMissing(branch: branch, container: container))
            }
            if index == branches.count - 1 { return .resolved(child.branchEndpoint) }
            // Stay at the next container instead of following its selected branch
            // into a destination that no longer owns the nested branch map.
            container = child.path.scopes.prefix { $0.presentationDeclaration?.isGlobal != true }
                .last { $0.activeBranch != nil } ?? child
        }
        return .inactive
    }
}

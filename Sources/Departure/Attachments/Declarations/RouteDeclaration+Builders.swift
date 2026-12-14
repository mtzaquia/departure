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

/// Combines local declarations and reusable maps in the same scope.
@resultBuilder
public enum RouteDeclarationBuilder {
    public static func buildBlock(_ components: [RouteScopeDeclaration]...) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildOptional(_ component: [RouteScopeDeclaration]?) -> [RouteScopeDeclaration] { component ?? [] }
    public static func buildEither(first component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildEither(second component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildArray(_ components: [[RouteScopeDeclaration]]) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildExpression(_ expression: some RouteDeclaration) -> [RouteScopeDeclaration] { [.init(routes: expression._routeDeclarations)] }
    public static func buildExpression(_ expression: RouteMap) -> [RouteScopeDeclaration] { expression.scopeDeclarations }
    public static func buildExpression(_ expression: ModalRouteMap) -> [RouteScopeDeclaration] { expression.scopeDeclarations }
    public static func buildExpression(_ expression: Branches) -> [RouteScopeDeclaration] { expression.declarations }
}

/// Builds sheets, covers, and reusable modal maps.
/// Each entry's children accept the complete local declaration language.
@resultBuilder
public enum ModalRouteDeclarationBuilder {
    public static func buildBlock(_ components: [RouteScopeDeclaration]...) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildOptional(_ component: [RouteScopeDeclaration]?) -> [RouteScopeDeclaration] { component ?? [] }
    public static func buildEither(first component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildEither(second component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildArray(_ components: [[RouteScopeDeclaration]]) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildExpression(_ expression: Sheet) -> [RouteScopeDeclaration] { [.init(routes: expression._routeDeclarations)] }
    public static func buildExpression(_ expression: Cover) -> [RouteScopeDeclaration] { [.init(routes: expression._routeDeclarations)] }
    public static func buildExpression(_ expression: ModalRouteMap) -> [RouteScopeDeclaration] { expression.scopeDeclarations }
}

/// Composes reusable sheet and cover declarations.
///
/// Only sheets, covers, and other modal maps are accepted at this level.
/// Each entry's child builder accepts the full route declaration language.
public struct ModalRouteMap: Sendable {
    let declarations: [RouteScopeDeclaration]
    let destinations: [AnyRouteDestination]

    var scopeDeclarations: [RouteScopeDeclaration] {
        (destinations.isEmpty ? [] : [.init(destinations: destinations)]) + declarations
    }

    /// Creates reusable modal declarations and destination contributions.
    ///
    /// Composition does not add a navigation scope. Destination values contribute
    /// to one catalog for the complete root tree, with no map-specific overrides.
    ///
    /// - Parameters:
    ///   - declarations: Sheets, covers, and modal maps to compose.
    ///   - destinations: Typed builders and destination collections for this map.
    public init(
        @ModalRouteDeclarationBuilder _ declarations: () -> [RouteScopeDeclaration],
        @RouteDestinationBuilder destinations: () -> [AnyRouteDestination] = { [] }
    ) {
        self.declarations = declarations()
        self.destinations = destinations()
    }
}

/// Builds a branch group using only ``Branch`` declarations.
@resultBuilder
public enum BranchDeclarationBuilder {
    public static func buildBlock(_ components: [RouteScopeDeclaration]...) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildOptional(_ component: [RouteScopeDeclaration]?) -> [RouteScopeDeclaration] { component ?? [] }
    public static func buildEither(first component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildEither(second component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    public static func buildArray(_ components: [[RouteScopeDeclaration]]) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    public static func buildExpression<S>(_ expression: Branch<S>) -> [RouteScopeDeclaration] { expression.routeScopeDeclarations }
}

/// Composable definitions. Inserting a map contributes declarations without creating a scope.
public struct RouteMap: Sendable {
    let declarations: [RouteScopeDeclaration]
    let destinations: [AnyRouteDestination]
    var scopeDeclarations: [RouteScopeDeclaration] {
        (destinations.isEmpty ? [] : [.init(destinations: destinations)]) + declarations
    }
    /// Creates declarations and optionally labels their receiving scope in diagnostics.
    ///
    /// A scope accepts one explicit ID across its containing declaration and composed maps.
    /// Conflicting IDs emit a warning and the scope uses a generated ID.
    ///
    /// Destination values contribute to one catalog for the complete root tree.
    /// Reusing a value is allowed; distinct destination values for the same route
    /// type conflict across all composed maps, including the root's contributions.
    ///
    /// - Parameters:
    ///   - id: An optional diagnostic label for the receiving scope.
    ///   - declarations: Routes, branches, and maps contributed to the receiving scope.
    ///   - destinations: Typed builders and destination collections for this contribution.
    public init(
        id: AnyHashable? = nil,
        @RouteDeclarationBuilder _ declarations: () -> [RouteScopeDeclaration],
        @RouteDestinationBuilder destinations: () -> [AnyRouteDestination] = { [] }
    ) {
        self.declarations = (id.map { [.init(scopeID: $0)] } ?? []) + declarations()
        self.destinations = destinations()
    }
}

/// Defines an application's local routes, optional global map, and shared destinations.
/// Global maps are accepted only at this root; nested maps declare local navigation.
public struct RootRouteMap: Sendable {
    let scopeID: AnyHashable?
    let declarations: [RouteScopeDeclaration]
    let destinations: [AnyRouteDestination]
    var scopeDeclarations: [RouteScopeDeclaration] {
        (destinations.isEmpty ? [] : [.init(destinations: destinations)]) + declarations
    }
    /// Creates local navigation, global declarations, and shared destination builders.
    ///
    /// ``GlobalMap`` is accepted only in this root
    /// builder. All destinations contributed by this map and its composed maps
    /// form one catalog. Each route type accepts one destination value; repeating
    /// that value is allowed. Different values conflict and disable that type
    /// throughout the tree. Destination views are evaluated only when rendered.
    ///
    /// - Parameters:
    ///   - id: An optional diagnostic label for the application root scope.
    ///   - routes: Local declarations and optional global maps.
    ///   - destinations: Destination builders and collections available to this tree.
    public init(
        id: AnyHashable? = nil,
        @RootRouteDeclarationBuilder _ routes: () -> [RouteScopeDeclaration],
        @RouteDestinationBuilder destinations: () -> [AnyRouteDestination] = { [] }
    ) {
        scopeID = id
        declarations = routes()
        self.destinations = destinations()
    }
}

/// Builds local declarations and root-only global maps.
///
/// Ordinary maps and route child builders do not accept global maps.
@resultBuilder
public enum RootRouteDeclarationBuilder {
    /// Combines root declaration groups.
    public static func buildBlock(_ components: [RouteScopeDeclaration]...) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    /// Includes an optional root declaration group.
    public static func buildOptional(_ component: [RouteScopeDeclaration]?) -> [RouteScopeDeclaration] { component ?? [] }
    /// Includes the first selected conditional group.
    public static func buildEither(first component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    /// Includes the second selected conditional group.
    public static func buildEither(second component: [RouteScopeDeclaration]) -> [RouteScopeDeclaration] { component }
    /// Combines root declaration groups produced by a loop.
    public static func buildArray(_ components: [[RouteScopeDeclaration]]) -> [RouteScopeDeclaration] { components.flatMap { $0 } }
    /// Includes ordinary route declarations at the root.
    public static func buildExpression(_ expression: some RouteDeclaration) -> [RouteScopeDeclaration] { [.init(routes: expression._routeDeclarations)] }
    /// Composes a feature map and its destination builders at the root.
    public static func buildExpression(_ expression: RouteMap) -> [RouteScopeDeclaration] { expression.scopeDeclarations }
    /// Composes local modal declarations at the root.
    public static func buildExpression(_ expression: ModalRouteMap) -> [RouteScopeDeclaration] { expression.scopeDeclarations }
    /// Includes the root's branch container.
    public static func buildExpression(_ expression: Branches) -> [RouteScopeDeclaration] { expression.declarations }
    /// Includes routes available from every live scope in this routing owner.
    public static func buildExpression(_ expression: GlobalMap) -> [RouteScopeDeclaration] {
        [.init(globals: expression.scopeDeclarations)]
    }
}

/// Groups sheets and covers available throughout one routing owner.
///
/// Declare this map in ``RootRouteMap``. Global requests present above the current
/// modal flow without crawling back to the map root. Entries have independent
/// lifetimes and child definitions.
public struct GlobalMap: Sendable {
    let scopeDeclarations: [RouteScopeDeclaration]

    /// Creates globally available modal declarations and destination contributions.
    /// - Parameters:
    ///   - declarations: Sheets, covers, and reusable modal maps.
    ///   - destinations: Builders contributed to the root's shared destination catalog.
    public init(
        @ModalRouteDeclarationBuilder _ declarations: () -> [RouteScopeDeclaration],
        @RouteDestinationBuilder destinations: () -> [AnyRouteDestination] = { [] }
    ) {
        scopeDeclarations = [.init(destinations: destinations())] + declarations().map { declaration in
            guard case .routes(let routes) = declaration.content else { return declaration }
            return .init(routes: routes.map { $0.globallyAvailable() })
        }
    }
}

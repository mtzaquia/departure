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

/// Each placement in a map has its own identity, even when two branches
/// include the same declaration. All visits to that placement share this object.
final class CompiledRoute: Sendable {
    let source: AnyRouteDeclaration
    let destination: AnyRouteDestination?
    let childScope: RouteDefinitions

    var routeType: any Route.Type { source.routeType }
    var presentationKind: RoutePresentationKind { source.presentationKind }
    var isGlobal: Bool { source.isGlobal }

    /// A conflict disables the declaration. A missing builder still shadows
    /// outer declarations and produces a specific warning when requested.
    fileprivate init?(_ source: AnyRouteDeclaration, destinations: RouteDestinationBindings) {
        let binding = destinations.binding(for: source.routeType)
        if case .conflict? = binding { return nil }
        self.source = source
        destination = binding?.declaration
        childScope = RouteDefinitions(source.children, id: source.scopeID, destinations: destinations)
        if destination == nil {
            log.departureWarning("Route `\(source.routeType)` has no destination builder in its assembled map.")
        }
    }
}

/// Immutable definitions shared by every runtime instance of one map occurrence.
final class RouteDefinitions: Sendable {
    struct BranchContainer {
        let concurrent: Bool
        let branches: OrderedStorage<AnyHashable, DeclarationBinding<RouteDefinitions>>

        init(concurrent: Bool, declarations: [RouteScopeDeclaration], destinations: RouteDestinationBindings) {
            self.concurrent = concurrent
            var branches = OrderedStorage<AnyHashable, DeclarationBinding<RouteDefinitions>>()
            for declaration in declarations {
                guard case .branch(let branch, let children) = declaration.content else {
                    preconditionFailure("A Branches group accepts only Branch declarations.")
                }
                if branches[branch] == nil {
                    branches[branch] = .declared(RouteDefinitions(children, destinations: destinations))
                } else {
                    branches[branch] = .conflict
                    log.departureWarning("Conflicting branch declarations for `\(branch)`; the branch is disabled.")
                }
            }
            self.branches = branches
        }
    }

    static let empty = RouteDefinitions([])
    let scopeID: DeclarationBinding<AnyHashable>?
    private let routesByType: OrderedStorage<ObjectIdentifier, DeclarationBinding<CompiledRoute>>
    let branchContainer: DeclarationBinding<BranchContainer>?
    let globals: RouteDefinitions?
    let presentationStyles: Set<RoutePresentationKind>
#if DEBUG
    let traceDeclarations: [RouteScopeDeclaration]
    let traceDestinations: RouteDestinationBindings
#endif

    convenience init(_ declarations: [RouteScopeDeclaration], id: AnyHashable? = nil) {
        let destinations = RouteDestinationBindings(declarations: declarations)
        let globals = declarations.flatMap { declaration -> [RouteScopeDeclaration] in
            if case .globals(let children) = declaration.content { return children }
            return []
        }
        self.init(declarations, id: id, destinations: destinations,
                  globals: globals.isEmpty ? nil : RouteDefinitions(globals, destinations: destinations))
    }

    fileprivate init(_ declarations: [RouteScopeDeclaration], id: AnyHashable? = nil,
                     destinations: RouteDestinationBindings, globals: RouteDefinitions? = nil) {
        self.globals = globals
#if DEBUG
        traceDeclarations = declarations
        traceDestinations = destinations
#endif
        var scopeID = id.map { DeclarationBinding.declared($0) }
        var routes = OrderedStorage<ObjectIdentifier, DeclarationBinding<CompiledRoute>>()
        var branchContainer: DeclarationBinding<BranchContainer>?
        for declaration in declarations {
            switch declaration.content {
            case .destinations, .globals:
                break
            case .scopeID(let id):
                if scopeID == nil {
                    scopeID = .declared(id)
                } else {
                    scopeID = .conflict
                    log.departureWarning("Multiple explicit IDs were declared for one scope. Using a generated scope ID.")
                }
            case .branches(let concurrent, let children):
                if branchContainer == nil {
                    branchContainer = .declared(BranchContainer(concurrent: concurrent, declarations: children, destinations: destinations))
                } else {
                    branchContainer = .conflict
                    log.departureWarning(
                        "A scope accepts exactly one `Branches` group, including through composed RouteMaps. "
                            + "Combine its Branch declarations in one group and set `concurrent` there. "
                            + "Conflicting groups disable this scope's branch container."
                    )
                }
            case .branch:
                preconditionFailure("Declare Branch values inside one Branches group.")
            case .routes(let declarations):
                for route in declarations {
                    let type = ObjectIdentifier(route.routeType)
                    guard routes[type] == nil else {
                        routes[type] = .conflict
                        log.departureWarning("Conflicting route declarations for `\(route.routeType)`; the route is disabled in this scope.")
                        continue
                    }
                    routes[type] = CompiledRoute(route, destinations: destinations).map(DeclarationBinding.declared) ?? .conflict
                }
            }
        }
        routesByType = routes
        presentationStyles = Set(routes.values.compactMap { $0.declaration?.presentationKind })
        self.scopeID = scopeID
        self.branchContainer = branchContainer
    }

    var routeAttachments: [CompiledRoute] { routesByType.values.compactMap(\.declaration) }
    func routeBinding(for type: any Route.Type) -> DeclarationBinding<CompiledRoute>? { routesByType[ObjectIdentifier(type)] }
}

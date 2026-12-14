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

/// One route occurrence in a map, with presentation metadata and child definitions.
///
/// The root map supplies destination builders when it assembles the declarations.
public struct AnyRouteDeclaration: Sendable, Hashable, RouteDeclaration {
    let identity: UUID
    let routeType: any Route.Type
    let presentation: RoutePresentation
    let scopeID: AnyHashable?
    let children: [RouteScopeDeclaration]
    private(set) var isGlobal = false

    init(_ route: any Route.Type, presentation: RoutePresentation, id: AnyHashable? = nil, children: [RouteScopeDeclaration] = []) {
        identity = UUID()
        routeType = route
        self.presentation = presentation
        scopeID = id
        self.children = children
    }

    func globallyAvailable() -> Self {
        var occurrence = self
        occurrence.isGlobal = true
        return occurrence
    }

    public var _routeDeclarations: [AnyRouteDeclaration] { [self] }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
    public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(identity) }

    var presentationKind: RoutePresentationKind { presentation.declaredStyle }
}

typealias RoutePresentationKind = RoutePresentation.Style

/// A declaration group in a map. Branch groups preserve their own child definitions.
public struct RouteScopeDeclaration: Sendable, Hashable {
    enum Content: Sendable, Hashable {
        case scopeID(AnyHashable)
        case routes([AnyRouteDeclaration])
        case destinations([AnyRouteDestination])
        case globals([RouteScopeDeclaration])
        case branch(AnyHashable, children: [RouteScopeDeclaration])
        case branches(concurrent: Bool, children: [RouteScopeDeclaration])
    }
    let content: Content
    var branch: AnyHashable? {
        if case let .branch(value, _) = content { return value }
        return nil
    }
    var routes: [AnyRouteDeclaration] {
        if case let .routes(routes) = content { return routes }
        return []
    }
    init(routes: [AnyRouteDeclaration]) {
        content = .routes(routes)
    }
    init(destinations: [AnyRouteDestination]) {
        content = .destinations(destinations)
    }
    init<Selection: Hashable>(branch: Selection, children: [RouteScopeDeclaration]) {
        content = .branch(AnyHashable(branch), children: children)
    }
    init(branches: [RouteScopeDeclaration], concurrent: Bool) {
        content = .branches(concurrent: concurrent, children: branches)
    }
    init(globals: [RouteScopeDeclaration]) { content = .globals(globals) }
    init(scopeID: AnyHashable) {
        content = .scopeID(scopeID)
    }

}

/// A declaration that contributes presentation rules to a route map.
public protocol RouteDeclaration {
    var _routeDeclarations: [AnyRouteDeclaration] { get }
}

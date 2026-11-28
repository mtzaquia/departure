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

/// Installs a ``Router`` and the root route scope.
///
/// ```swift
/// WithRouter(routes: AppRoutes.root) {
///     AppView()
/// }
/// ```
public struct WithRouter<Content: View>: View {
    @State private var router: RouterEngine
    private let presentationModifier: AnyRoutePresentationModifier?
    @ViewBuilder private let content: Content

    public var body: some View {
        content
            .routingAutomatically()
            .routeScopeEnvironment(router.root, router: router)
            .environment(\.routerEngine, router)
            .environment(\.routePresentationModifier, presentationModifier)
    }

    /// Creates the application's routing host with local and global declarations.
    /// - Parameters:
    ///   - routes: Definitions shared by this routing owner.
    ///   - router: An optional owner handle for app-level navigation.
    ///   - content: The application's root content.
    public init(routes: RootRouteMap, router: RootRouter? = nil, @ViewBuilder content: () -> Content) {
        self.init(routes: routes, router: router, modifier: nil, content: content)
    }

    /// Creates a routing host that applies a SwiftUI modifier to each routed destination.
    ///
    /// Pushes, replacements, sheets, and covers receive the modifier, including
    /// global routes and destinations reached through branches. Style the application
    /// root and branch roots with ordinary SwiftUI modifiers on those views.
    ///
    /// Read `@Environment(\.routePresentation)` in the modifier for the destination's
    /// live effective style. Environment values installed by the modifier are visible
    /// in both ``RouteContext/environment`` and the destination view's environment.
    ///
    /// - Parameters:
    ///   - routes: Definitions shared by this routing owner.
    ///   - router: An optional owner handle for app-level navigation.
    ///   - presentationModifier: The modifier applied at each routed destination.
    ///   - content: The application's root content.
    public init<Modifier: ViewModifier>(routes: RootRouteMap, router: RootRouter? = nil,
                                        presentationModifier: Modifier, @ViewBuilder content: () -> Content) {
        self.init(routes: routes, router: router, modifier: AnyRoutePresentationModifier(presentationModifier),
                  content: content)
    }

    private init(routes: RootRouteMap, router: RootRouter?, modifier: AnyRoutePresentationModifier?,
                 @ViewBuilder content: () -> Content) {
        let engine = router?.engine ?? RouterEngine(routes: routes)
        engine.configureMap(routes)
        self._router = State(wrappedValue: engine)
        self.presentationModifier = modifier
        self.content = content()
    }
}

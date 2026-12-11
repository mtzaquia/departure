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
/// Without an explicit ``RootRouter``, SwiftUI creates the engine and compiles
/// the first map once for this view's identity. Keep a supplied owner stable
/// across updates. It adopts the first map it receives.
///
/// ```swift
/// WithRouter(routes: AppRoutes.root) {
///     AppView()
/// }
/// ```
public struct WithRouter<Content: View>: View {
    @StateObject private var routerStorage: RouterStorage
    private let presentationModifier: AnyRoutePresentationModifier?
    @ViewBuilder private let content: Content

    public var body: some View {
        let router = routerStorage.engine
        return content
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
        if let router {
            router.engine.configureMap(routes)
            self._routerStorage = StateObject(wrappedValue: RouterStorage(engine: router.engine))
        } else {
            self._routerStorage = StateObject(wrappedValue: RouterStorage(engine: RouterEngine(routes: routes)))
        }
        self.presentationModifier = modifier
        self.content = content()
    }
}

private final class RouterStorage: ObservableObject {
    let engine: RouterEngine

    init(engine: RouterEngine) {
        self.engine = engine
    }
}

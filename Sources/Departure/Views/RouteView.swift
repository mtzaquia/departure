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

/// The view Departure uses to render a visit. Supply content with `RouteDestination`.
public struct RouteView: View {
    let scope: RouteScope
    @RouterEnvironment private var router
    @Environment(\.routePresentation) private var inheritedPresentation
    @Environment(\.routePresentationModifier) private var presentationModifier
    private let effectivePresentationStyle: RoutePresentation.Style?
    private weak var nativePresentation: NativePresentationLifetime?
    init(scope: RouteScope, nativePresentation: NativePresentationLifetime? = nil,
         effectivePresentationStyle: RoutePresentation.Style? = nil) {
        self.scope = scope
        self.nativePresentation = nativePresentation
        self.effectivePresentationStyle = effectivePresentationStyle
    }
    public var body: some View {
        destinationContent
            .routingAutomatically(nativePresentation: nativePresentation)
            .routeScopeEnvironment(scope, router: router)
            .environment(\.routePresentation, presentation)
    }

    @ViewBuilder
    private var destinationContent: some View {
        let content = DestinationContent(scope: scope)
        if let presentationModifier {
            content.modifier(presentationModifier)
        } else {
            content
        }
    }

    private var presentation: RoutePresentationState {
        guard let declaration = scope.presentationDeclaration else { return inheritedPresentation }
        return inheritedPresentation.presenting(declaration.source, effectiveStyle: effectivePresentationStyle)
    }
}

private struct DestinationContent: View {
    let scope: RouteScope
    @RouterEnvironment private var router
    @Environment(\.self) private var environment
    var body: some View {
        if let route = scope.route, let destination = scope.presentationDeclaration?.destination {
            destination.build(route, RouteContext(
                router: Router(engine: router, scope: scope),
                unwindRoute: router.unwindRouteAction(from: scope),
                presentation: environment.routePresentation,
                environment: environment
            ))
        }
    }
}

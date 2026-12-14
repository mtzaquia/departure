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

/// A navigation request whose view is supplied by a `RouteDestination`.
///
/// Conform to `Equatable` to let Departure reuse an equal visit at the matched
/// declaration. Include every field that should distinguish two visits.
public protocol Route: Identifiable where ID == ObjectIdentifier {
    /// Chooses whether to present this route, reroute, or drop the request.
    ///
    /// Each routing owner evaluates one resolver chain at a time for local and
    /// global routes. You can await an app decision here. Keep redirect chains
    /// finite and return ``RouteResolution/reroute(_:)`` to redirect. Awaiting a
    /// second presentation on this owner would block both requests.
    /// The resolver runs in the caller's task and uses cooperative cancellation.
    /// The default implementation returns ``RouteResolution/allow``.
    func resolveRoute() async -> RouteResolution
}

public extension Route {
    /// Identifies the route type. Visit reuse depends on the declaration and equality.
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(Self.self) }
    func resolveRoute() async -> RouteResolution { .allow }
}

/// The next step in a presentation request.
public enum RouteResolution {
    /// Look up the declaration for this route.
    case allow
    /// Resolve another route in this request. The original route is not replayed.
    case reroute(any Route)
    /// End the request without changing navigation.
    case drop
}

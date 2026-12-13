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

/// A view of a root or branch's forward chain. Only continuation edges own destinations.
final class RoutePath {
    private(set) weak var owner: RouteScope?

    init(owner: RouteScope) { self.owner = owner }

    var scopes: [RouteScope] { owner.map { destinations(after: $0) } ?? [] }
    var isEmpty: Bool { first == nil }
    var count: Int { scopes.count }
    var first: RouteScope? { owner?.continuation }
    var last: RouteScope? {
        var scope = first
        while let next = scope?.continuation { scope = next }
        return scope
    }

    func branchPaths(includingInactive: Bool) -> [RoutePath] {
        guard let owner else { return [] }
        return ([owner] + scopes).flatMap { $0.branchPaths(includingInactive: includingInactive) }
    }

    func append(_ scope: RouteScope) {
        (last ?? owner)?.append(scope)
    }

    func contains(_ scope: RouteScope) -> Bool {
        var current = owner
        while let position = current {
            if position === scope { return true }
            current = position.continuation
        }
        return false
    }

    func keepThrough(_ scope: RouteScope) {
        guard contains(scope) else { return }
        scope.removeContinuation()
    }

    func scopesRemoved(after scope: RouteScope) -> [RouteScope] {
        contains(scope) ? destinations(after: scope) : []
    }

    private func destinations(after scope: RouteScope) -> [RouteScope] {
        guard let first = scope.continuation else { return [] }
        return Array(sequence(first: first) { $0.continuation })
    }
}

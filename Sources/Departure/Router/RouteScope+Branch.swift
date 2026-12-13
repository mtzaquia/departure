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
import SwiftUI

// MARK: - Derived State

extension RouteScope {
    // Enumerate owned branch paths for unwind plans and presentation projections.
    func branchPaths(includingInactive: Bool = true) -> [RoutePath] {
        let branches = branchScopes.keys.compactMap { branch in
            includingInactive || participates(inBranch: branch) ? branchScopes[branch] : nil
        }
        return branches.flatMap { branch in
            [branch.path] + branch.path.branchPaths(includingInactive: includingInactive)
        }
    }

    var selectedBranchScope: RouteScope? {
        activeBranch.flatMap { branchScopes[$0] }
    }

    var isConcurrent: Bool {
        definitions.branchContainer?.declaration?.concurrent == true
    }

    var activeLocalScope: RouteScope { endpoint(includingGlobals: true) }

    // Global children are addressed through the global's own router.
    var branchEndpoint: RouteScope { endpoint(includingGlobals: false) }

    private func endpoint(includingGlobals: Bool) -> RouteScope {
        var scope = self
        while let next = scope.continuation ?? scope.selectedBranchScope {
            if !includingGlobals && next.presentationDeclaration?.isGlobal == true { break }
            scope = next
        }
        return scope
    }

    func participates(inBranch branch: AnyHashable) -> Bool {
        return isConcurrent || activeBranch == branch
    }

    var enclosingBranches: [(owner: RouteScope, branch: AnyHashable)] {
        // A global starts a foreground flow. Its presenter remains in the
        // ancestry for dismissal and handler lookup.
        ancestry.prefix { $0.presentationDeclaration?.isGlobal != true }.compactMap { scope in
            guard let branch = scope.branchID, let owner = scope.parent else { return nil }
            return (owner, branch)
        }
    }

    var participatesInNavigation: Bool {
        enclosingBranches.allSatisfy { $0.owner.participates(inBranch: $0.branch) }
    }

    var stableModalHost: RouteScope {
        guard tree?.root.definitions.globals != nil else { return self }
        let presentingRoot = modalRoot
        // SwiftUI can destroy a tab's presentation modifier on deselection.
        // Anchor the native modal outside the tab, without moving its route.
        return enclosingBranches.last { owner, _ in
            owner.modalRoot === presentingRoot && !owner.isConcurrent
                && owner.isAvailableForPresentation && owner.presentationHostID != nil
        }?.owner ?? self
    }

    var globalModalHost: RouteScope {
        let presentingRoot = modalRoot
        // A global can outlive a native pop. Prefer the outermost available
        // host at this modal level while keeping logical ancestry.
        let hosts = ancestry.reversed().filter { $0.modalRoot === presentingRoot && $0.presentationHostID != nil }
        return hosts.first(where: \.isAvailableForPresentation) ?? hosts.first ?? self
    }
}

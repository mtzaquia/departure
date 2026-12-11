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
        return branches.flatMap { [$0.path] + $0.branchPaths(includingInactive: includingInactive) }
            + path.scopes.flatMap { $0.branchPaths(includingInactive: includingInactive) }
    }

    var activeBranch: AnyHashable {
        access(keyPath: \.branchContainer)
        return branchContainer?.selectedBranch ?? id
    }

    var isConcurrent: Bool {
        definitions.branchContainer?.declaration?.concurrent == true
    }

    var activeLocalScope: RouteScope {
        path.last?.activeLocalScope
        ?? branchScopes[activeBranch]?.activeLocalScope
        ?? self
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
        let presentingLane = lane
        // SwiftUI can destroy a tab's presentation modifier on deselection.
        // Anchor the native modal outside the tab, without moving its route.
        return enclosingBranches.last { owner, _ in
            owner.lane === presentingLane && !owner.isConcurrent
                && owner.isAvailableForPresentation && owner.presentationHostID != nil
        }?.owner ?? self
    }

    var globalModalHost: RouteScope {
        let presentingLane = lane
        // A global can outlive a native pop. Prefer the outermost available
        // presentation host within its lane, while keeping logical ancestry.
        let hosts = ancestry.reversed().filter { $0.lane === presentingLane && $0.presentationHostID != nil }
        return hosts.first(where: \.isAvailableForPresentation) ?? hosts.first ?? self
    }
}

// MARK: - Selection

extension RouteScope {
    @discardableResult
    func setActiveBranch(_ branch: AnyHashable, writesBinding: Bool = true) -> Bool {
        guard !hasConflictingBranchSelection else { return false }
        if writesBinding, let selection = branchSelection, !selection.setValue(branch) { return false }
        var container = branchContainer ?? BranchContainerState(selectedBranch: branch)
        let update = {
            container.selectedBranch = branch
            self.branchContainer = container
        }
        if activeBranch != branch { withMutation(keyPath: \.branchContainer, update) }
        else { update() }
        return true
    }
}

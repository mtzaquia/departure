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

/// Definitions for a named child scope.
public struct Branch<Selection: Hashable & Sendable>: Sendable {
    let selection: Selection
    let declarations: [RouteScopeDeclaration]
    /// Declares a branch with a unique selection value and its own local routes.
    public init(_ selection: Selection, @RouteDeclarationBuilder _ declarations: () -> [RouteScopeDeclaration]) {
        self.selection = selection
        self.declarations = declarations()
    }
    var routeScopeDeclarations: [RouteScopeDeclaration] { [.init(branch: selection, children: declarations)] }
}

/// Branches keep independent paths and share one sheet or cover at each modal level.
public struct Branches: Sendable {
    let declarations: [RouteScopeDeclaration]
    /// Creates independent branch paths with optional concurrent participation.
    /// By default the first valid branch is selected and only the selected branch
    /// participates. Use `concurrent: true` for columns that can participate together.
    /// Put local routes inside each `Branch` and shared routes beside the group.
    /// A receiving scope accepts exactly one group, including through composed maps.
    public init(concurrent: Bool = false, @BranchDeclarationBuilder _ declarations: () -> [RouteScopeDeclaration]) {
        self.declarations = [.init(branches: declarations(), concurrent: concurrent)]
    }
}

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

import Observation
import Foundation

extension RouterEngine {
    /// Owns the outgoing views until native teardown finishes. Only the
    /// removal plan can change, and only before the graph is committed.
    @Observable
    final class NavigationOperation {
        enum Outgoing: Equatable {
            case standard
            case retain(PresentedRoute)
            case disablePushAnimation
        }

        private enum Removal {
            case planned(RouteTree.UnwindPlan)
            case committed(RouteTree.UnwindPlan)
            case finished
        }

        @ObservationIgnored private var removal: Removal
        var outgoing: [PresentationKey: Outgoing] = [:]
        var rehostingGlobal: RouteScope?

        init(plan: RouteTree.UnwindPlan) {
            removal = .planned(plan)
        }

        var pendingNativeDismissal: RouteTree.UnwindPlan? {
            guard case .planned(let plan) = removal, case .nativeDismissal = plan.reason else { return nil }
            return plan
        }

        var removedScopes: [RouteScope] {
            switch removal {
            case .planned(let plan), .committed(let plan): plan.removedScopes
            case .finished: []
            }
        }

        /// A native dismissal can refresh an unwind after its handler runs.
        /// Never apply the same removal twice.
        func commit(updatedUnwindPlan: RouteTree.UnwindPlan? = nil) -> RouteTree.UnwindPlan? {
            guard case .planned(let original) = removal else { return nil }
            let plan = updatedUnwindPlan ?? original
            removal = .committed(plan)
            return plan
        }

        func finishTeardown() {
            removal = .finished
            outgoing = [:]
            rehostingGlobal = nil
        }
    }

    /// The caller already awaits teardown. A host arriving early can leave
    /// the result here. Only a branch still mounting needs to suspend the caller.
    final class PendingPresentation {
        let route: any Route
        let match: ResolvedRouteTarget

        private enum State {
            case preparing
            case waitingForHost(CheckedContinuation<RouteScope?, Never>)
            case finished(RouteScope?)
        }
        private var state: State = .preparing

        init(route: any Route, match: ResolvedRouteTarget) {
            self.route = route
            self.match = match
        }

        var isWaitingForHost: Bool {
            if case .waitingForHost = state { return true }
            return false
        }

        func finish(at destination: RouteScope?) {
            switch state {
            case .preparing: state = .finished(destination)
            case .waitingForHost(let caller):
                state = .finished(destination)
                caller.resume(returning: destination)
            case .finished: break
            }
        }

        func result() async -> RouteScope? {
            switch state {
            case .finished(let destination): return destination
            case .preparing: return await withCheckedContinuation { state = .waitingForHost($0) }
            case .waitingForHost: preconditionFailure("Only the presenting task can await this destination.")
            }
        }
    }
}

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
    /// Removal and insertion can finish in either order. The caller waits for both.
    @Observable
    final class NavigationOperation {
        struct Presentation {
            let route: any Route
            let match: ResolvedRouteTarget
        }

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

        private enum Insertion {
            case pending(Presentation)
            case finished(RouteScope?)
        }

        @ObservationIgnored private var removal: Removal
        @ObservationIgnored private var insertion: Insertion
        @ObservationIgnored private var completion: CheckedContinuation<RouteScope?, Never>?
        var outgoing: [PresentationKey: Outgoing] = [:]
        var rehostingGlobal: RouteScope?

        init(plan: RouteTree.UnwindPlan, presentation: Presentation? = nil) {
            removal = .planned(plan)
            insertion = presentation.map(Insertion.pending) ?? .finished(nil)
        }

        init(awaitingHost presentation: Presentation) {
            removal = .finished
            insertion = .pending(presentation)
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

        var presentation: Presentation? {
            guard case .pending(let presentation) = insertion else { return nil }
            return presentation
        }

        var awaitingHost: Presentation? {
            guard case .finished = removal else { return nil }
            return presentation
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
            resumeIfFinished()
        }

        func discardPresentation() { completePresentation(at: nil) }

        func completePresentation(at scope: RouteScope?) {
            guard case .pending = insertion else { return }
            insertion = .finished(scope)
            resumeIfFinished()
        }

        func waitForPresentation() async -> RouteScope? {
            if case .finished = removal, case .finished(let result) = insertion { return result }
            return await withCheckedContinuation { completion = $0 }
        }

        private func resumeIfFinished() {
            guard case .finished = removal, case .finished(let result) = insertion else { return }
            let waiter = completion
            completion = nil
            waiter?.resume(returning: result)
        }
    }
}

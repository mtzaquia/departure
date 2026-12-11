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

extension RouterEngine {
    final class PresentationRequest {
        let readiness: PendingNavigation.Request
        var route: any Route { readiness.route }
        var isWaitingToCommit = false
        var commitDecision: CheckedContinuation<Void, Never>?

        init(_ route: any Route) {
            readiness = PendingNavigation.Request(route: route)
        }

        func finishCommitDecision() {
            isWaitingToCommit = false
            let waiter = commitDecision
            commitDecision = nil
            waiter?.resume()
        }
    }

    var hasPresentationAwaitingInsertion: Bool {
        guard let acceptedPresentationRequest else { return false }
        return presentationAdmission !== acceptedPresentationRequest
    }

    /// Resolution is serial. A request may yield admission once its routing
    /// mutation has committed and only native readiness is outstanding.
    func beginPresentationRequest(_ request: PresentationRequest) async -> Bool {
        guard presentationAdmission != nil else {
            presentationAdmission = request
            return true
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                request.readiness.continuation = continuation
                bufferedPresentationRequest?.readiness.resume()
                bufferedPresentationRequest = request
                // A request parked behind an independent unwind is still
                // waiting for its turn. A pending insertion is already accepted.
                if pendingRoute?.request != nil { replacePendingRoute(nil) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.bufferedPresentationRequest === request else { return }
                self?.bufferedPresentationRequest = nil
                request.readiness.resume()
            }
        }
    }

    func releasePresentationAdmission(_ request: PresentationRequest) {
        guard presentationAdmission === request else { return }
        presentationAdmission = bufferedPresentationRequest
        bufferedPresentationRequest = nil
        // Keep admission reserved across the wake-up so another caller cannot
        // overtake the granted waiter before it resumes and checks its own state.
        presentationAdmission?.readiness.resume(true)
    }

    func finishPresentationRequest(_ request: PresentationRequest) {
        if acceptedPresentationRequest === request { acceptedPresentationRequest = nil }
        request.finishCommitDecision()
        releasePresentationAdmission(request)
    }

    func acceptPresentationRequest(_ request: PresentationRequest) {
        acceptedPresentationRequest = request
        if pendingRoute?.operation != nil { replacePendingRoute(nil) }
        request.finishCommitDecision()
    }

    /// Only a resolved contender gets a turn before an accepted request
    /// resumes. Its live-tree validation decides which request proceeds.
    func canResumePresentation(_ request: PresentationRequest) async -> Bool {
        if acceptedPresentationRequest === request, !Task.isCancelled, !isNavigating,
           let contender = presentationAdmission, contender !== request, contender.isWaitingToCommit {
            await withCheckedContinuation { contender.commitDecision = $0 }
        }
        return !Task.isCancelled && acceptedPresentationRequest === request
    }

    func waitToCommitPresentation(_ request: PresentationRequest, origin: RouteRequestOrigin) async -> Bool {
        request.isWaitingToCommit = true
        return await withTaskCancellationHandler {
            while isNavigating {
                let ready = await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume(returning: false) }
                    else { request.readiness.continuation = continuation }
                }
                guard ready, !Task.isCancelled, navigationSource(origin) != nil else { return false }
            }
            return true
        } onCancel: {
            Task { @MainActor in request.readiness.resume() }
        }
    }
}

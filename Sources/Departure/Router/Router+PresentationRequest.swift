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
    /// Each caller owns its resolver and its suspension. Waking a caller never
    /// runs its resolver or inserts a destination on the waking task.
    final class PresentationRequest {
        let route: any Route
        let origin: RouteRequestOrigin
        private(set) var continuation: CheckedContinuation<Bool, Never>?
        var isWaitingToCommit = false
        private var decision: CheckedContinuation<Void, Never>?

        init(_ route: any Route, origin: RouteRequestOrigin) {
            self.route = route
            self.origin = origin
        }

        /// A queued request still needs its caller. After acceptance, the
        /// matched presenter can outlive that caller during crawlback.
        func wait(in engine: RouterEngine) async -> Bool {
            let ready: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { waiter in
                    if Task.isCancelled { waiter.resume(returning: false) }
                    else { continuation = waiter }
                }
            } onCancel: {
                Task { @MainActor in self.resume(false) }
            }
            return ready && !Task.isCancelled && engine.navigationSource(origin) != nil
        }

        func resume(_ ready: Bool) {
            let waiter = continuation
            continuation = nil
            waiter?.resume(returning: ready)
        }

        func waitForDecision() async {
            await withCheckedContinuation { decision = $0 }
        }

        func finishDecision() {
            isWaitingToCommit = false
            let waiter = decision
            decision = nil
            waiter?.resume()
        }
    }

    @discardableResult
    func requestRouteWhenReady(
        _ route: any Route,
        origin: RouteRequestOrigin? = nil,
        reportsMissingBranch: Bool = true
    ) async -> RouteScope? {
        #if DEBUG
        guard DepartureLogTrace.id != nil else {
            return await DepartureLogTrace.$id.withValue(DepartureLogTrace.nextID(prefix: "r")) {
                await requestRouteWhenReady(route, origin: origin, reportsMissingBranch: reportsMissingBranch)
            }
        }
        #endif

        let origin = origin ?? RouteRequestOrigin(scope: currentRouteScope)
        guard !Task.isCancelled, navigationSource(origin, reportsMissingBranch: reportsMissingBranch) != nil else { return nil }

        let request = PresentationRequest(route, origin: origin)
        defer { finishPresentationRequest(request) }
        guard await beginPresentationRequest(request) else { return nil }

        log.departureDebug(.routeRequested(route: route))
        guard let resolved = await resolveRouteChain(startingWith: route) else { return nil }
        if isNavigating, !(await waitToCommit(request)) { return nil }

        let destination = await presentResolvedRoute(resolved, request: request)
        if !isNavigating, acceptedPresentationRequest === request {
            await dismissInactiveBranchModal()
        }
        return destination.flatMap { $0.belongs(to: tree) ? $0 : nil }
    }

    // One resolver runs at a time. Only the newest caller waiting to start survives.
    private func beginPresentationRequest(_ request: PresentationRequest) async -> Bool {
        waitingRequest?.resume(false)
        if presentationAdmission != nil {
            waitingRequest = request
            guard await request.wait(in: self), presentationAdmission === request else { return false }
        } else {
            waitingRequest = nil
            presentationAdmission = request
        }
        if isNavigating && acceptedPresentationRequest == nil {
            return await waitForIndependentUnwind(request)
        }
        return true
    }

    /// An independent unwind can start before or during resolution. A request
    /// parked here remains replaceable until it reclaims its turn.
    private func waitForIndependentUnwind(_ request: PresentationRequest) async -> Bool {
        guard waitingRequest == nil else { return false }
        presentationAdmission = nil
        waitingRequest = request
        repeat {
            guard await request.wait(in: self), waitingRequest === request else { return false }
        } while isNavigating
        waitingRequest = nil
        presentationAdmission = request
        return true
    }

    /// A resolved contender gets to validate its destination before an older
    /// accepted insertion resumes. A suspended resolver cannot hold up insertion.
    private func waitToCommit(_ request: PresentationRequest) async -> Bool {
        guard acceptedPresentationRequest != nil else { return await waitForIndependentUnwind(request) }
        request.isWaitingToCommit = true
        while isNavigating {
            guard await request.wait(in: self) else { return false }
        }
        return true
    }

    func navigationDidFinish() {
        if let current = presentationAdmission {
            if current.isWaitingToCommit { current.resume(true) }
        } else {
            waitingRequest?.resume(true)
        }
    }

    func releasePresentationAdmission(_ request: PresentationRequest) {
        guard presentationAdmission === request else { return }
        // Reserve the resolver turn before waking its next owner.
        presentationAdmission = waitingRequest
        waitingRequest = nil
        presentationAdmission?.resume(true)
    }

    private func finishPresentationRequest(_ request: PresentationRequest) {
        if waitingRequest === request { waitingRequest = nil }
        if acceptedPresentationRequest === request { acceptedPresentationRequest = nil }
        request.finishDecision()
        releasePresentationAdmission(request)
    }

    func acceptPresentationRequest(_ request: PresentationRequest) {
        acceptedPresentationRequest = request
        replacePendingPresentation(nil)
        request.finishDecision()
    }

    func canResumePresentation(_ request: PresentationRequest) async -> Bool {
        if acceptedPresentationRequest === request, !Task.isCancelled, !isNavigating,
           let contender = presentationAdmission, contender !== request, contender.isWaitingToCommit {
            await contender.waitForDecision()
        }
        return !Task.isCancelled && acceptedPresentationRequest === request
    }

    private func resolveRouteChain(startingWith route: any Route) async -> (any Route)? {
        var candidate = route

        while !Task.isCancelled {
            let resolution: RouteResolution = await candidate.resolveRoute()
            switch resolution {
            case .allow:
                return candidate

            case .reroute(let rerouted):
                log.departureDebug(.routeRerouted(from: candidate, to: rerouted))
                candidate = rerouted

            case .drop:
                log.departureDebug(.routeDroppedResolution)
                return nil
            }
        }
        return nil
    }
}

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
import os

/// Global Departure configuration.
public enum Departure {
    /// The amount of diagnostic detail emitted by Departure in debug builds.
    public enum DebugLogLevel: Sendable {
        /// Disables optional Departure diagnostics.
        case off
        /// Shows requests, routing decisions, outcomes, and resulting route paths.
        case normal
        /// Includes the adopted map tree and destination bindings, declaration lookup
        /// strategy, lifecycle, and waiting details in addition to normal logs.
        case trace
    }

    private nonisolated static let debugLock = OSAllocatedUnfairLock(initialState: DebugLogLevel.off)

    /// Controls the amount of Departure engine logging emitted in debug builds.
    ///
    /// ```swift
    /// Departure.debug = .trace
    /// ```
    public nonisolated static var debug: DebugLogLevel {
        get { debugLock.withLock { $0 } }
        set { debugLock.withLock { $0 = newValue } }
    }
}

nonisolated let log = Logger(subsystem: "eu.lelfe.departure", category: "Departure")

enum DepartureLogTrace {
    @TaskLocal static var id: String?

    static func nextID(prefix: String) -> String {
        "\(prefix):\(UUID().uuidString.prefix(8))"
    }
}

private struct LogLine {
    enum Category: String { case action, branch, map, path, route, scope, unwind }
    enum Marker: String {
        case request = "⇢", success = "✓", detail = "•"
        case reroute = "↪", waiting = "⏳", skipped = "⊘"
    }

    let category: Category
    let marker: Marker
    let message: String

    init(_ category: Category, _ marker: Marker, _ message: String) {
        self.category = category
        self.marker = marker
        self.message = message
    }

    var renderedMessage: String {
        let trace = DepartureLogTrace.id.map { "[\($0)]" } ?? ""
        return "[\(category.rawValue)]\(trace) \(marker.rawValue) \(message)"
    }
}

enum DepartureWarningEvent {
    case pushHostOutsideNavigationStack
    case routeDroppedNoDeclaration(routeType: any Route.Type)
    case branchTargetMissing(branch: AnyHashable, container: RouteScope)
    case branchContainerMissing(branch: AnyHashable, source: RouteScope)
    case branchRoutingTargetMissing(branch: AnyHashable, parent: RouteScope)
    case branchPresentationWaitingForHost(routeType: any Route.Type, branch: AnyHashable, container: RouteScope)
    case unwindRouteTargetMissing(target: RouterEngine.UnwindSelection)
    case unwindPayloadUnhandled(routeType: any Route.Type, payloadType: Any.Type)
    case unwindPayloadSourceRemoved(payloadType: Any.Type)

    var renderedMessage: String { line.renderedMessage }

    var privateBranchValue: AnyHashable? {
        switch self {
        case let .branchTargetMissing(branch, _),
             let .branchContainerMissing(branch, _),
             let .branchRoutingTargetMissing(branch, _),
             let .branchPresentationWaitingForHost(_, branch, _):
            return branch
        default:
            return nil
        }
    }

    private var line: LogLine {
        switch self {
        case .pushHostOutsideNavigationStack:
            return .init(.route, .skipped, "cannot push from an automatic routing host outside a NavigationStack. "
                + "Add `.routing()` to the content inside your NavigationStack, "
                + "for example: `NavigationStack { Root().routing() }`.")
        case let .routeDroppedNoDeclaration(routeType):
            return .init(.route, .skipped, "dropped \(String(reflecting: routeType)) — no declaration found")
        case let .branchTargetMissing(branch, container):
            return .init(.branch, .skipped, "cannot target a \(String(describing: type(of: branch.base))) branch in "
                + "\(branchScopeName(container)) — no matching Branch declaration")
        case let .branchContainerMissing(branch, source):
            return .init(.branch, .skipped, "cannot target a \(String(describing: type(of: branch.base))) branch from "
                + "\(branchScopeName(source)) — no enclosing Branches group was captured")
        case let .branchRoutingTargetMissing(branch, parent):
            return .init(.branch, .skipped, ".routing(_:) found no \(String(describing: type(of: branch.base))) branch in "
                + "\(branchScopeName(parent)), so content inherits its parent scope")
        case let .branchPresentationWaitingForHost(routeType, branch, container):
            return .init(.branch, .waiting, "still waiting to present \(departureDebugName(for: routeType)) in a "
                + "\(String(describing: type(of: branch.base))) branch in \(branchScopeName(container)). "
                + "Check that the branch content mounts with .routing(branchValue) and that its presentation host is available.")
        case let .unwindRouteTargetMissing(target):
            let description = switch target {
            case .policy(.current): "a live destination"
            case .policy(.nearestModal): "an enclosing modal"
            case let .routeType(type): "a live \(departureDebugName(for: type))"
            }
            return .init(.unwind, .skipped, "could not find \(description) from the source scope")
        case let .unwindPayloadUnhandled(routeType, payloadType):
            return .init(.unwind, .skipped, "unwound \(String(describing: routeType)) without delivering its "
                + "\(String(describing: payloadType)) payload — no matching UnwindHandler")
        case let .unwindPayloadSourceRemoved(payloadType):
            return .init(.unwind, .skipped, "could not deliver \(String(describing: payloadType)) unwind payload"
                + " — the captured source left navigation")
        }
    }

    private func branchScopeName(_ scope: RouteScope) -> String {
        if let route = scope.route { return departureDebugName(for: type(of: route)) }
        if let route = scope.currentRoute { return "a branch of \(departureDebugName(for: type(of: route)))" }
        return scope.branchID == nil ? "the application root" : "a root-owned branch"
    }
}

enum DepartureLogEvent {
#if DEBUG
    case mapAdopted(definitions: RouteDefinitions, ownerID: UUID)
#endif
    case actionCompleted(action: any Action)
    case actionDirectInvocationEnded(action: any Action, error: any Error)
    case actionFailed(action: any Action, error: any Error)
    case actionIntercepted(action: any Action, scope: RouteScope)
    case actionInterceptorFinished(action: any Action)
    case actionNoInterceptor(action: any Action, scope: RouteScope, currentRoute: (any Route.Type)?)
    case actionRequested(action: any Action)
    case actionRerouteDropped(action: any Action)
    case actionRerouteRequested(action: any Action, route: any Route)
    case actionRunning(action: any Action, currentRoute: (any Route.Type)?)
    case branchActivated(from: AnyHashable, to: AnyHashable, scope: RouteScope)
    case branchActivationRejected(from: AnyHashable, to: AnyHashable, scope: RouteScope)
    case branchActivationSkipped(branch: AnyHashable, scope: RouteScope)
    case pathCleared(removedCount: Int)
    case pathTrimmed(keepThrough: RouteScope, removedCount: Int)
    case pathUnchanged(keepThrough: RouteScope)
    case pendingRouteResuming(route: any Route)
    case ios17PushDismissalDeferred(scope: RouteScope)
    case ios17PushDismissalDropped(scope: RouteScope)
    case ios17PushDismissalResumed(scope: RouteScope)
    case routeAcceptedAppend(route: any Route)
    case routeAppendSuperseded(route: any Route)
    case routeAppendPreparing(route: any Route, match: RouterEngine.ResolvedRouteTarget)
    case routeAppended(route: any Route, path: String, match: RouterEngine.ResolvedRouteTarget)
    case routeDroppedBranchActivationFailed(branch: AnyHashable)
    case routeDroppedResolution
    case routeLookupStarted(routeType: any Route.Type, activePath: String)
    case globalRouteWithoutPresentationHost(routeType: any Route.Type)
    case routeNoOpEquivalent(route: any Route, currentRoute: any Route)
    case routeMatched(route: any Route, match: RouterEngine.ResolvedRouteTarget)
    case routePendingWaitingForActivatedBranchHost(route: any Route, branch: AnyHashable)
    case routeRequested(route: any Route)
    case routeRerouted(from: any Route, to: any Route)
    case scopeInstalledInView(scope: RouteScope)
    case scopeUninstalledFromView(scope: RouteScope)
    case viewExitWaitProgress(remaining: Int)
    case viewExitWaitSkipped
    case viewExitWaitStarted(installed: Int)
    case ios17ViewExitWaitTimedOut(scope: RouteScope)
    case resetToRootRequested
    case unwindAccepted(keepThrough: RouteScope, removing: Int)
    case unwindCompleted(path: String)
    case unwindPreviousRequested
    case unwindRequested(target: RouterEngine.UnwindSelection)
    case unwindSkippedNoRoute
}

extension Logger {
    func departureDebug(_ event: @autoclosure () -> DepartureLogEvent) {
#if DEBUG
        let logLevel = Departure.debug
        guard logLevel != .off else { return }
        let event = event()
        guard logLevel == .trace || event.logLevel == .normal else { return }

        if let dump = event.standardOutputDump {
            // Unified logging truncates large dynamic strings, including multiline trees.
            Swift.print(dump)
        } else {
            let message = event.renderedMessage
            debug("\(message, privacy: .public)")
        }
#endif
    }

    func departureWarning(_ message: @autoclosure () -> String) {
        let message = message()
        warning("\(message, privacy: .public)")
    }

    func departureWarning(_ event: @autoclosure () -> DepartureWarningEvent) {
        let event = event()
        let message = event.renderedMessage
        if let branch = event.privateBranchValue {
            warning("\(message, privacy: .public) | branch=\(String(describing: branch), privacy: .private)")
        } else {
            warning("\(message, privacy: .public)")
        }
    }

    func departureInfo(_ message: @autoclosure () -> String) {
        let message = message()
        info("\(message, privacy: .public)")
    }
}

#if DEBUG
extension DepartureLogEvent {
    // Keep filtering independent of rendering so normal logging skips trace formatting.
    var logLevel: Departure.DebugLogLevel {
        switch self {
        case .mapAdopted, .actionRunning, .actionNoInterceptor,
             .pathCleared, .pathTrimmed, .pathUnchanged,
             .ios17PushDismissalDeferred, .ios17PushDismissalDropped, .ios17PushDismissalResumed,
             .routeAppendPreparing, .routeLookupStarted, .scopeInstalledInView, .scopeUninstalledFromView,
             .viewExitWaitProgress, .viewExitWaitSkipped, .viewExitWaitStarted, .ios17ViewExitWaitTimedOut:
            .trace
        default:
            .normal
        }
    }

    var message: String { line.message }
    var renderedMessage: String { line.renderedMessage }

    var standardOutputDump: String? {
        guard case .mapAdopted = self else { return nil }
        return renderedMessage
    }

    private func running(_ action: any Action, from route: (any Route.Type)?) -> String {
        "running \(action.departureDebugDescription) from \(route.map { String(reflecting: $0) } ?? "root")"
    }

    private func appendedMessage(route: any Route, path: String, match: RouterEngine.ResolvedRouteTarget) -> String {
        let owner = match.presentingScope
        let ownerName = owner.route.map { departureDebugName(for: type(of: $0)) }
            ?? (owner.branchID == nil ? "root" : "branch")
        let host = switch owner.presentationHost {
        case .automatic: "automatic"
        case .explicit: "explicit"
        case .missing: "missing"
        case .conflict: "conflict"
        }
        let style = if case .cover(let transition) = match.declaration.presentationKind {
            "cover.\(transition)"
        } else {
            String(describing: match.declaration.presentationKind)
        }
        var message = "appended \(route.departureDebugDescription) to path"
            + " | style=\(style) owner=\(ownerName) host=\(host)"
            + "\n  path: \(path)"
        if match.declaration.presentationKind == .push,
           owner.routePresentation?.declaredStyle.isModal == true,
           case .automatic = owner.presentationHost {
            message += "\n  hint: \(ownerName) has no explicit routing host."
                + " If its RouteDestination creates a NavigationStack, add `.routing()`"
                + " to the root content inside that stack."
        }
        return message
    }

    private var line: LogLine {
        switch self {
        case let .mapAdopted(definitions, ownerID):
            .init(.map, .success, "adopted routing map owner=\(ownerID.uuidString.prefix(8))\n\(definitions.departureMapTrace)")
        case let .actionCompleted(action):
            .init(.action, .success, "completed \(action.departureDebugDescription)")
        case let .actionDirectInvocationEnded(action, error):
            .init(.action, .skipped, "ended without delivery \(action.departureDebugDescription) — \(String(describing: error))")
        case let .actionFailed(action, error):
            .init(.action, .skipped, "failed \(action.departureDebugDescription) — \(String(describing: error))")
        case let .actionIntercepted(action, scope):
            .init(.action, .detail, "intercepted \(action.departureDebugDescription) in \(scope.departureDebugDescription)")
        case let .actionInterceptorFinished(action):
            .init(.action, .success, "interceptor finished \(action.departureDebugDescription)")
        case let .actionNoInterceptor(action, scope, currentRoute):
            .init(.action, .detail, "no interceptor in \(scope.departureDebugDescription) — \(running(action, from: currentRoute))")
        case let .actionRequested(action):
            .init(.action, .request, "requested \(action.departureDebugDescription)")
        case let .actionRerouteDropped(action):
            .init(.action, .skipped, "reroute dropped — \(action.departureDebugDescription) already rerouted once")
        case let .actionRerouteRequested(action, route):
            .init(.action, .reroute, "\(action.departureDebugDescription) rerouted to \(route.departureDebugDescription)")
        case let .actionRunning(action, currentRoute):
            .init(.action, .detail, running(action, from: currentRoute))
        case let .branchActivated(previousBranch, branch, scope):
            .init(.branch, .success, "switched from \(previousBranch.departureDebugDescription)"
                + " to \(branch.departureDebugDescription) in \(scope.departureDebugDescription)")
        case let .branchActivationRejected(previousBranch, branch, scope):
            .init(.branch, .skipped, "kept \(previousBranch.departureDebugDescription);"
                + " \(branch.departureDebugDescription) was rejected by \(scope.departureDebugDescription)")
        case let .branchActivationSkipped(branch, scope):
            .init(.branch, .skipped, "kept \(branch.departureDebugDescription) active in \(scope.departureDebugDescription)")
        case let .pathCleared(removedCount):
            .init(.path, .detail, "path cleared | removed=\(removedCount)")
        case let .pathTrimmed(keepThrough, removedCount):
            .init(.path, .detail, "path trimmed | keepThrough=\(keepThrough.unwindDebugDescription) | removed=\(removedCount)")
        case let .pathUnchanged(keepThrough):
            .init(.path, .detail, "path unchanged | keepThrough=\(keepThrough.unwindDebugDescription)")
        case let .pendingRouteResuming(route):
            .init(.route, .success, "resuming pending \(route.departureDebugDescription)")
        case let .ios17PushDismissalDeferred(scope):
            .init(.unwind, .waiting, "iOS 17 push dismissal deferred until view exit | scope=\(scope.departureDebugDescription)")
        case let .ios17PushDismissalDropped(scope):
            .init(.unwind, .skipped, "iOS 17 push dismissal write-back dropped"
                + " | reason=pending plan invalidated | scope=\(scope.departureDebugDescription)")
        case let .ios17PushDismissalResumed(scope):
            .init(.unwind, .detail, "iOS 17 push dismissal resumed after view exit | scope=\(scope.departureDebugDescription)")
        case let .routeAcceptedAppend(route):
            .init(.route, .success, "will append \(route.departureDebugDescription)")
        case let .routeAppendSuperseded(route):
            .init(.route, .skipped, "dropped \(route.departureDebugDescription) — superseded while waiting for replaced scopes")
        case let .routeAppendPreparing(route, _):
            .init(.route, .detail, "preparing append for \(route.departureDebugDescription)")
        case let .routeAppended(route, path, match):
            .init(.route, .success, appendedMessage(route: route, path: path, match: match))
        case let .routeDroppedBranchActivationFailed(branch):
            .init(.route, .skipped, "dropped route — could not activate branch \(branch.departureDebugDescription)")
        case .routeDroppedResolution:
            .init(.route, .skipped, "dropped by route resolution")
        case let .routeLookupStarted(routeType, activePath):
            .init(.route, .detail, "looking up \(departureDebugName(for: routeType))"
                + " | strategy=surviving navigation ancestry, nearest scope first"
                + "\n  active path: \(activePath)")
        case let .globalRouteWithoutPresentationHost(routeType):
            .init(.route, .detail, "no mounted presentation host for global \(departureDebugName(for: routeType)) in foreground ancestry")
        case let .routeNoOpEquivalent(route, currentRoute):
            .init(.route, .skipped, "kept \(currentRoute.departureDebugDescription)"
                + " — already equivalent to \(route.departureDebugDescription)")
        case let .routeMatched(route, match):
            .init(.route, .detail, "matched \(route.departureDebugDescription) — \(match.departureDebugDescription)")
        case let .routePendingWaitingForActivatedBranchHost(route, branch):
            .init(.route, .waiting, "waiting to present \(route.departureDebugDescription)"
                + " until branch \(branch.departureDebugDescription) mounts")
        case let .routeRequested(route):
            .init(.route, .request, "requested \(route.departureDebugDescription)")
        case let .routeRerouted(route, newRoute):
            .init(.route, .reroute, "\(route.departureDebugDescription) rerouted to \(newRoute.departureDebugDescription)")
        case let .scopeInstalledInView(scope):
            .init(.scope, .detail, "scope installed in view | scope=\(scope.departureDebugDescription)")
        case let .scopeUninstalledFromView(scope):
            .init(.scope, .detail, "scope uninstalled from view | scope=\(scope.departureDebugDescription)")
        case let .viewExitWaitProgress(remaining):
            .init(.route, .waiting, "view exit wait progress | remaining=\(remaining)")
        case .viewExitWaitSkipped:
            .init(.route, .detail, "view exit wait skipped | reason=no installed scopes")
        case let .viewExitWaitStarted(installed):
            .init(.route, .waiting, "view exit wait started | installed=\(installed)")
        case let .ios17ViewExitWaitTimedOut(scope):
            .init(.route, .skipped, "iOS 17 view exit wait timed out — forcing reconciliation"
                + " | scope=\(scope.departureDebugDescription)")
        case .resetToRootRequested:
            .init(.unwind, .request, "requested reset to application root")
        case let .unwindAccepted(keepThrough, removing):
            .init(.unwind, .detail, "removing \(removing) route scope\(removing == 1 ? "" : "s")"
                + " through \(keepThrough.unwindDebugDescription)")
        case let .unwindCompleted(path):
            .init(.unwind, .success, "completed\n  path: \(path)")
        case .unwindPreviousRequested:
            .init(.unwind, .request, "requested to previous route (scope-anchored)")
        case let .unwindRequested(target):
            .init(.unwind, .request, "requested \(target.departureDebugDescription)")
        case .unwindSkippedNoRoute:
            .init(.unwind, .skipped, "skipped — no route to remove")
        }
    }
}

extension RouterEngine.ResolvedRouteTarget {
    var departureDebugDescription: String {
        let placementDescription = branchID.map {
            "branch \($0.departureDebugDescription)"
        } ?? "local scope"

        let description = "\(declaration.departureDebugDescription) • \(placementDescription)"
            + " • lookup=\(lookupStrategy.departureDebugDescription)"
        guard presentingScope !== declaringScope
        else {
            return description
        }

        return "\(description) • declared at \(declaringScope.unwindDebugDescription) • presents at \(presentingScope.unwindDebugDescription)"
    }
}

private extension RouteScope {
    var unwindDebugDescription: String {
        previousRouteScope == nil ? "owner" : "scope(\(departureDebugDescription))"
    }
}

private extension RouterEngine.ResolvedRouteTarget.LookupStrategy {
    var departureDebugDescription: String {
        switch self {
        case .currentPath:
            "current route path, nearest scope first"
        case .global:
            "root global catalog, presented above the foreground"
        case .selectedBranch:
            "selected branch destination"
        case .rootDeclarations:
            "application root declarations, active branch before local and inactive branches"
        }
    }
}
#endif

extension RouterEngine.UnwindSelection {
    var departureDebugDescription: String {
        switch self {
        case let .policy(policy): String(describing: policy)
        case let .routeType(type): "from \(departureDebugName(for: type))"
        }
    }
}

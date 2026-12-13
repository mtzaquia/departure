import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Tracks native views for one visit without retaining the visit or its path.
@Observable
final class RouteLifecycle {
    private struct Weak<Value: AnyObject> { weak var value: Value? }

    private enum Installation {
        case never, detached
        // Model-only installations have no anchor. A released native anchor
        // must stay unavailable until SwiftUI supplies its replacement.
        case installed(UUID, Weak<PlatformView>?)
    }

    @ObservationIgnored private var installation: Installation = .never
    @ObservationIgnored private var attachments: [Weak<RouteScopeAttachment>] = []
    @ObservationIgnored private var readinessWaits: [Weak<RouteScopeReadiness>] = []

    var hostID: UUID? {
        guard case .installed(let id, _) = installation else { return nil }
        return id
    }

    var hasEverInstalled: Bool {
        if case .never = installation { return false }
        return true
    }

    var isInstalled: Bool {
        access(keyPath: \.isInstalled)
        return hostID != nil
    }

    var isAvailable: Bool {
        access(keyPath: \.isAvailable)
        guard case .installed(_, let anchor) = installation else { return false }
        return anchor.map { $0.value?.window != nil } ?? true
    }

    @discardableResult
    func attach(_ view: PlatformView?, id: UUID) -> Bool {
        let becameInstalled = hostID == nil
        update(.installed(id, view.map { Weak(value: $0) }))
        return becameInstalled
    }

    @discardableResult
    func detach(id: UUID) -> Bool {
        guard hostID == id else { return false }
        update(.detached)
        return true
    }

    func availabilityDidChange(id: UUID) {
        guard hostID == id else { return }
        update(installation)
    }

    private func update(_ next: Installation) {
        withMutation(keyPath: \.isAvailable) {
            switch (installation, next) {
            case (.installed, .installed):
                installation = next
            default:
                withMutation(keyPath: \.isInstalled) { installation = next }
            }
        }
        // A brief attach and detach can occur in the same SwiftUI update.
        reconcileAttachments()
        checkReadiness()
    }

    // A native sheet or cover completes on dismissal, even if its hosting view
    // remains installed. A released owner still counts as a completed modal.
    private enum PresentationCompletion {
        case host
        case native(Weak<NativePresentationLifetime>)
    }
    @ObservationIgnored private var presentationCompletion: PresentationCompletion = .host
    @ObservationIgnored private(set) var nativePresentationGeneration = 0

    fileprivate var usesNativeCompletion: Bool {
        if case .native = presentationCompletion { return true }
        return false
    }

    fileprivate func isAwaitingEnd(of scope: RouteScope) -> Bool {
        switch presentationCompletion {
        case .host: isInstalled
        case .native(let owner): owner.value?.presentation?.scope === scope
        }
    }

    func trackNativePresentation(_ owner: NativePresentationLifetime) {
        presentationCompletion = .native(.init(value: owner))
    }
    func nativePresentationDidEnd() { checkReadiness() }
    func isNativePresentationOwned(by owner: NativePresentationLifetime) -> Bool {
        if case .native(let current) = presentationCompletion { return current.value === owner }
        return false
    }

    fileprivate func endNativePresentationForRehosting(_ scope: RouteScope) {
        nativePresentationGeneration += 1
        if case .native(let owner) = presentationCompletion {
            presentationCompletion = .native(.init(value: nil))
            owner.value?.beginDismissal(of: ObjectIdentifier(scope))
            checkReadiness()
        }
    }

    enum Ownership: Equatable { case pending, managed, unmanaged }

    func ownership(of view: PlatformView) -> Ownership {
        guard case .installed(_, let anchor) = installation,
              let managedView = anchor?.value, let managedWindow = managedView.window else { return .pending }
        if let window = view.window, window !== managedWindow { return .unmanaged }
        #if canImport(UIKit)
        guard let managedController = managedView.departureViewController,
              let candidateController = view.departureViewController else { return .pending }
        let managedRoot = managedController.departurePresentationRoot
        let candidateRoot = candidateController.departurePresentationRoot
        if candidateRoot !== managedRoot && candidateRoot.presentingViewController != nil { return .unmanaged }
        #endif
        return view.window == nil ? .pending : .managed
    }

    func observe(_ attachment: RouteScopeAttachment) {
        attachments.removeAll { $0.value == nil }
        if !attachments.contains(where: { $0.value === attachment }) { attachments.append(.init(value: attachment)) }
    }

    func stopObserving(_ attachment: RouteScopeAttachment) {
        attachments.removeAll { $0.value == nil || $0.value === attachment }
    }

    private func reconcileAttachments() {
        attachments.removeAll { $0.value == nil }
        for attachment in attachments { attachment.value?.reconcile() }
    }

    func observeReadiness(_ readiness: RouteScopeReadiness) {
        readinessWaits.removeAll { $0.value?.isPending != true }
        readinessWaits.append(.init(value: readiness))
    }

    private func checkReadiness() {
        readinessWaits.removeAll { $0.value?.isPending != true }
        for waiter in readinessWaits { waiter.value?.checkReadiness() }
    }
}

extension RouteScope {
    func endNativePresentationForRehosting() { lifecycle.endNativePresentationForRehosting(self) }

    private var isAwaitingOwnPresentationEnd: Bool { lifecycle.isAwaitingEnd(of: self) }

    /// AppKit dismissal also ends descendants whose managed hosts remain cached.
    var isAwaitingPresentationEnd: Bool {
        isAwaitingOwnPresentationEnd
            && !nativePresentationAncestors.contains { !$0.isAwaitingOwnPresentationEnd }
    }

    private var nativePresentationAncestors: [RouteScope] {
        #if canImport(AppKit)
        // AppKit can cache a sheet's managed hosts after native dismissal.
        return ancestry.dropFirst().filter { $0.lifecycle.usesNativeCompletion }
        #else
        // UIKit needs each managed controller's teardown before reusing its stack.
        return []
        #endif
    }

    @discardableResult
    func waitUntilInstalled(in engine: RouterEngine? = nil) async -> Bool {
        let eligible: (() -> Bool)? = engine.map { engine in { self.belongs(to: engine.tree) } }
        return await RouteScopeReadiness.wait(in: self, while: eligible) {
            engine == nil ? self.lifecycle.isInstalled : self.lifecycle.isAvailable
        }
    }

    @discardableResult
    func waitUntilPresentationEnded() async -> Bool {
        // A child pop can already be waiting when an enclosing native modal is dismissed.
        // Keep those completion sources observable after the outgoing graph is detached.
        let ancestors = nativePresentationAncestors
        return await RouteScopeReadiness.wait(in: self, observing: ancestors, cancellable: false) {
            !self.isAwaitingOwnPresentationEnd || ancestors.contains { !$0.isAwaitingOwnPresentationEnd }
        }
    }
}

#if canImport(UIKit)
private extension UIView {
    var departureViewController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

private extension UIViewController {
    var departurePresentationRoot: UIViewController {
        var controller: UIViewController? = self
        var root = self
        while let current = controller {
            root = current
            controller = current.parent
        }
        return root
    }
}
#endif

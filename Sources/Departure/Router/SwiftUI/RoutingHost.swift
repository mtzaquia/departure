/// Each routing modifier registers one role for the lifetime of its attachment.
enum RoutingHost {
    case automatic
    case explicit
    case branch(AnyRouteBranchSelection)

    var isAutomatic: Bool {
        if case .automatic = self { return true }
        return false
    }

    var selection: AnyRouteBranchSelection? {
        if case .branch(let selection) = self { return selection }
        return nil
    }

    /// Explicit registrations take precedence. An ambiguous set never
    /// falls back to another modifier or depends on registration order.
    enum Owner: Equatable {
        typealias ID = RouteScopeAttachment.ID
        case missing, automatic(ID), explicit(ID), conflict

        init(_ hosts: OrderedStorage<ID, RoutingHost>) {
            let explicit = hosts.keys.filter { hosts[$0]?.isAutomatic == false }
            let candidates = explicit.isEmpty ? hosts.keys : explicit
            guard let id = candidates.first else { self = .missing; return }
            guard candidates.count == 1 else { self = .conflict; return }
            self = explicit.isEmpty ? .automatic(id) : .explicit(id)
        }

        var id: ID? {
            switch self {
            case .automatic(let id), .explicit(let id): id
            case .missing, .conflict: nil
            }
        }
    }
}

extension RouteScope {
    var presentationHostID: RouteScopeAttachment.ID? { presentationHost.id }

    func presentationStyles(hostedBy id: RouteScopeAttachment.ID, automaticPushIsReady: Bool) -> Set<RoutePresentationKind> {
        guard presentationHostID == id else { return [] }
        let globals = tree?.root.definitions.globals
        var styles = definitions.presentationStyles.union(globals?.presentationStyles ?? [])
        if globals != nil, activeBranch != nil, !isConcurrent {
            // A branch sheet can become the native presenter of a global.
            styles.formUnion([.sheet, .cover(.slide), .cover(.fade)])
        }
        if case .automatic = presentationHost, !automaticPushIsReady { styles.remove(.push) }
        return styles
    }

    var hasConflictingPresentationHosts: Bool { presentationHost == .conflict }

    // Only branch bindings participate in selection, independently of
    // which modifier owns presentation.
    private var selections: [AnyRouteBranchSelection] { routingHosts.values.compactMap(\.selection) }

    var needsBranchSelectionSynchronization: Bool {
        guard let activeBranch else { return false }
        return selections.contains { $0.value() != activeBranch }
    }

    var hasConflictingBranchSelection: Bool { selections.count > 1 }

    var branchSelection: AnyRouteBranchSelection? {
        let bindings = selections
        return bindings.count == 1 ? bindings.first : nil
    }

    func branchSelection(ownedBy id: RouteScopeAttachment.ID) -> AnyRouteBranchSelection? {
        hasConflictingBranchSelection ? nil : routingHosts[id]?.selection
    }

    func restoreBranchSelection() {
        guard let activeBranch else { return }
        for selection in selections where selection.value() != activeBranch {
            _ = selection.setValue(activeBranch)
        }
    }
}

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

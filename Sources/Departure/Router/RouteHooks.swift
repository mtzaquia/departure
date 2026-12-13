import Foundation

/// Hook declarations belong to their modifiers. In-flight deliveries belong to
/// the outgoing visit and survive modifier replacement until all callers leave.
struct RouteHooks {
    final class Delivery {
        struct Key: Hashable {
            let receiver: ObjectIdentifier
            let hook: HookDeclarationIdentity
        }

        let key: Key
        let entry: Task<Void, Never>
        fileprivate(set) var participants = 1

        init(key: Key, entry: Task<Void, Never>) {
            self.key = key
            self.entry = entry
        }
    }

    private var sources: [AnyHashable: [AnyHookDeclaration]] = [:]
    private(set) var deliveries: [Delivery.Key: Delivery] = [:]

    mutating func beginDelivery(to receiver: RouteScope, hook: HookDeclarationIdentity,
                                invoke: @escaping @MainActor () async -> Void) -> Delivery {
        let key = Delivery.Key(receiver: ObjectIdentifier(receiver), hook: hook)
        if let delivery = deliveries[key] {
            delivery.participants += 1
            return delivery
        }
        let entry = Task { @MainActor in
            await withCheckedContinuation { started in
                Task { @MainActor in
                    // All participants wait for entry, even if the body suspends.
                    started.resume()
                    await invoke()
                }
            }
        }
        let delivery = Delivery(key: key, entry: entry)
        deliveries[key] = delivery
        return delivery
    }

    mutating func release(_ delivery: Delivery) {
        precondition(deliveries[delivery.key] === delivery)
        delivery.participants -= 1
        if delivery.participants == 0 { deliveries[delivery.key] = nil }
    }

    private var declarations: some Sequence<AnyHookDeclaration> { sources.values.joined() }

    fileprivate func binding(for identity: HookDeclarationIdentity) -> DeclarationBinding<AnyHookDeclaration>? {
        var match: AnyHookDeclaration?
        for declaration in declarations where declaration.identity == identity {
            guard match == nil else { return .conflict }
            match = declaration
        }
        return match.map(DeclarationBinding.declared)
    }

    private var conflicts: [HookDeclarationIdentity: AnyHookDeclaration] {
        var seen = Set<HookDeclarationIdentity>()
        var duplicates: [HookDeclarationIdentity: AnyHookDeclaration] = [:]
        for declaration in declarations where !seen.insert(declaration.identity).inserted {
            duplicates[declaration.identity] = declaration
        }
        return duplicates
    }

    fileprivate mutating func install(_ declarations: [AnyHookDeclaration], from source: AnyHashable) -> [AnyHookDeclaration] {
        let previous = conflicts
        sources[source] = declarations
        return conflicts.compactMap { previous[$0.key] == nil ? $0.value : nil }
    }

    fileprivate mutating func remove(_ source: AnyHashable) { sources[source] = nil }

    fileprivate func unwindHandler(for routeType: any Route.Type, payload: Any?, scopeID: AnyHashable) -> DeclarationBinding<AnyHookDeclaration>? {
        let exact = HookDeclarationIdentity.unwindHandler(ObjectIdentifier(routeType),
            payload: payload.map { ObjectIdentifier(type(of: $0)) })
        if let binding = binding(for: exact) { return binding }
        guard payload != nil else { return nil }

        let compatible = Set(declarations.compactMap { declaration -> HookDeclarationIdentity? in
            guard let handler = declaration.unwindHandler(for: routeType),
                  handler.payloadType != nil, handler.acceptsPayload(payload) else { return nil }
            return declaration.identity
        })
        guard let identity = compatible.first else { return nil }
        guard compatible.count == 1 else {
            log.departureWarning(
                "Multiple payload types accept the unwind of `\(String(reflecting: routeType))` "
                    + "in scope `\(scopeID)`; no handler was selected. Declare a handler for the exact payload type."
            )
            return .conflict
        }
        return binding(for: identity)
    }
}

extension RouteScope {
    func hookBinding(for identity: HookDeclarationIdentity, in tree: RouteTree) -> DeclarationBinding<AnyHookDeclaration>? {
        belongs(to: tree) ? hooks.binding(for: identity) : nil
    }

    func installHookDeclarations(sourceID: AnyHashable = "default", hookDeclarations: [AnyHookDeclaration]) {
        for conflict in hooks.install(hookDeclarations, from: sourceID) {
            log.departureWarning(
                "Conflicting hook declarations for `\(conflict.description)` in scope `\(id)`. "
                    + "The hook is disabled until only one declaration remains."
            )
        }
    }

    func uninstallHookDeclarations(sourceID: AnyHashable) { hooks.remove(sourceID) }

    func unwindHandlerBinding(for routeType: any Route.Type, payload: Any?, in tree: RouteTree) -> DeclarationBinding<AnyHookDeclaration>? {
        belongs(to: tree) ? hooks.unwindHandler(for: routeType, payload: payload, scopeID: id) : nil
    }
}

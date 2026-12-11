# Unwinding

Use `@UnwindRoute` to read a captured action, or call `router.unwind` to choose a boundary when issuing a command. Both accept `Router.UnwindTarget`:

```swift
@UnwindRoute(.nearestModal) private var unwindModal

// Either call dismisses the nearest sheet or cover, including its pushed screens.
await unwindModal()
await router.unwind(.nearestModal)
```

| Policy | Result |
| --- | --- |
| `.current` | Dismisses the captured destination and its descendants. Returns `false` at the application root or a branch root. This is the reader's default. |
| `.nearestModal` | Dismisses the nearest sheet or cover and all its descendants, regardless of push depth. Includes the current destination. |

Modal and route-type lookup follow the captured source's navigation ancestry. Use `.nearestModal` to dismiss a sheet or cover from the root of a column inside it.

A global route's captured action stays valid across exclusive branch switches and native dismissals beneath it. After a native dismissal, its result is routed from the new landing scope. An explicit ancestor unwind or `resetToRoot()` can remove the global and its descendants. The permanent application root cannot be dismissed.

`unwind` returns whether the request was accepted and finishes after native teardown. Await it before continuing a flow. If the unwind removes the requesting destination, obtain a fresh router from the owning `RootRouter` for the next presentation:

```swift
if await router.unwind(from: SettingsRoute.self) {
  await rootRouter.current.present(LoginRoute())
}
```

## Dismiss from a route

`@UnwindRoute` reads a local dismissal action. `RouteContext.unwindRoute` supplies the same `UnwindRouteAction` in destination builders. Actions stay tied to the exact scope where they were read, making them suitable for child views and callbacks.

```swift
struct EditorView: View {
  @UnwindRoute private var unwindRoute

  var body: some View {
    Button("Done") {
      Task { await unwindRoute() }
    }
  }
}
```

## Dismiss an enclosing flow

Supply a route type to read the nearest matching destination in the current scope's logical ancestry:

```swift
struct CheckoutConfirmationView: View {
  @UnwindRoute(CheckoutRoute.self) private var unwindCheckout

  var body: some View {
    Button("Done") {
      Task { await unwindCheckout() }
    }
  }
}
```

Use the same route type with the router's `from:` overload:

```swift
await router.unwind(from: CheckoutRoute.self)
await router.unwind(from: CheckoutRoute.self, payload: CheckoutResult.completed)
```

The action dismisses the matched `CheckoutRoute` and all its descendants. No publication modifier or custom environment key is needed. Lookup includes the current destination, crosses push and modal boundaries, and never searches sibling branches. If the route type appears more than once, the nearest occurrence wins.

Each read captures the resolved boundary. Newly pushed descendants are included when the action runs. A stored action never searches again or switches to a replacement route instance. Dismissal actions remain usable while that destination is live, even after the child that read them has popped.

A missing match returns `false` and emits a warning when invoked, including in Release builds and when debug logging is disabled. A removed capture returns `false`. Neither case falls back to dismissing another destination.

Consumers control whether to request dismissal and whether gestures are enabled in their destination views. Departure applies ordinary ancestor removal and reconciles native dismissal events. Typed payload delivery and native teardown completion are identical for local and ancestor actions.

## Reset navigation to the application root

Use a reset to clear navigation while retaining the application root:

```swift
await router.resetToRoot()
await router.resetToRoot(payload: SaveResult.saved)
```

A reset includes global presentations. Reset is a router command; it is not an `@UnwindRoute` policy.

The captured source must be live. Empty navigation and removed sources return `false`. If a reset removes the requesting route, it looks for that route's handler from its nearest surviving ancestor up to the application root. A branch root that survives can handle the result. A reset from `rootRouter.root` clears navigation without delivering route results. Accepted resets finish after native teardown.

Reset removes every branch owned by a removed container. Inactive pushes survive only in branches owned by the retained application root.

## Return a value

Pass a payload with an unwind and receive it with a typed handler.

```swift
.hooks {
  UnwindHandler(EditorRoute.self, expecting: SaveResult.self) { result in
    showToast(for: result)
  }
}

await unwindRoute(payload: SaveResult.saved)
```

SwiftUI’s `dismiss()` follows the same payload-free unwind path and triggers a matching handler.

Handlers report explicit unwind or dismissal requests, including native Back. A native dismissal beneath a global reports the dismissed destination and keeps the global available to deliver its own result later. Presenting a route does not notify handlers, even when finding its declaration, reusing an equal destination, or replacing a presentation removes existing destinations. The automatic dismissal of a branch's modal after deselection also leaves handlers uncalled.

Native and explicit unwinds enter the matching handler before committing the path change, while the outgoing source is still live. If the handler suspends to do asynchronous work, the unwind can finish before that work completes. A presentation requested by the handler waits for unwind completion, then checks whether its captured source is still live and whether the route has an eligible declaration.

Overlapping requests that match the same handler for the same outgoing route share one callback entry. If an unwind is cancelled after its handler starts, a later retry can notify the handler again.

Handlers are found from the surviving landing scope toward the application root. Only the first matching handler receives the notification and payload. An inactive scope can receive the notification if it survives the unwind.

A payload-bearing `.current` request from a captured scope that has already left a live router returns `false` and warns in Release builds as well as Debug builds. The warning identifies the payload type and omits the value.

An outgoing scope stops participating when it leaves navigation, even if its view is retained for dismissal. Multiple `.hooks` modifiers compose handlers keyed by route and expected payload type. A `String` handler and an `Int` handler for the same route coexist; duplicating the `String` key warns and disables only that key until one declaration remains. A conflicting applicable key stops lookup, including fallback to ancestors. A different payload key does not shadow a matching ancestor handler.

For a provided payload, a handler for its exact type takes precedence in the receiving scope. Otherwise, one compatible typed handler may receive it through the same cast used by the typed builder. Multiple compatible types without an exact match warn and stop lookup instead of selecting by installation order.

`UnwindHandler(Route.self) { ... }` handles only payload-free requests, including native dismissal. It does not run for a provided payload, even when no typed handler matches. An optional `nil` passed through `unwind(payload:)` remains a typed optional payload; use the payload-free overload to request a payload-free unwind.

Next: [Branches](branches.md)

# Unwinding

To open a sibling destination, call `await router.present(...)` directly. Departure can [crawl back to the enclosing declaration](routing.md#present-a-sibling-by-crawling-back) and present the destination in one request. Use an explicit unwind when you want to dismiss a flow or return a value.

Choose when to find the dismissal boundary. Both forms use `Router.UnwindTarget`.

| When to choose | Example |
| --- | --- |
| Capture the boundary when the view reads it | Declare `@UnwindRoute(.nearestModal) private var unwindModal` and call `await unwindModal()` later. |
| Look up the boundary from a router when issuing the command | Call `await router.unwind(.nearestModal)`. |

| Policy | Result |
| --- | --- |
| `.current` | Dismisses the captured destination and its descendants. Returns `false` at the application root or a branch root. This is the reader's default. |
| `.nearestModal` | Dismisses the nearest sheet or cover and all its descendants, regardless of push depth. Includes the current destination. |

Modal and route-type lookup follow the captured source's navigation ancestry. Use `.nearestModal` to dismiss a sheet or cover from the root of a column inside it.

`unwind` returns whether the request was accepted and finishes after native teardown. Await it before continuing a flow. If the unwind removes the requesting destination, obtain a fresh router from the owning `RootRouter` for the next presentation:

```swift
if await router.unwind(from: SettingsRoute.self) {
  await rootRouter.current.present(LoginRoute())
}
```

## What happens when a route leaves?

Suppose Settings is a sheet with a global Login above it. The reason Settings leaves determines whether its handler runs and whether Login stays open.

| What removes Settings? | Which handler can run? | What happens to Login? |
| --- | --- | --- |
| An explicit unwind of Settings | Settings’ handler | Leaves with Settings |
| `resetToRoot()` | The requesting route’s handler if that route leaves | Leaves with all global routes |
| SwiftUI dismisses Settings | Settings’ payload-free handler | Stays open on a surviving host |
| `present` removes Settings to reach a sibling, reuse a route or replace a destination | None | Leaves if it belongs to the removed flow |
| Switching exclusive branches | None | Stays open. Settings waits to dismiss while it hosts Login. |

When Login survives, its captured unwind action stays valid. After a native dismissal beneath it, Login returns its result through its new ancestry. The permanent application root always survives.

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

To choose the boundary at call time and send a result, use the router’s `from:` overload.

```swift
await router.unwind(from: CheckoutRoute.self, payload: CheckoutResult.completed)
```

The action dismisses the matched `CheckoutRoute` and all its descendants. No publication modifier or custom environment key is needed. Lookup includes the current destination, crosses push and modal boundaries, and never searches sibling branches. If the route type appears more than once, the nearest occurrence wins.

Each read captures the resolved boundary. Newly pushed descendants are included when the action runs. A stored action never searches again or switches to a replacement route instance. Dismissal actions remain usable while that destination is live, even after the child that read them has popped.

A missing match returns `false` and emits a warning when invoked, including in Release builds and when debug logging is disabled. A removed capture returns `false`. Neither case falls back to dismissing another destination.

Consumers control whether to request dismissal and whether gestures are enabled in their destination views. Departure applies ordinary ancestor removal and reconciles native dismissal events. Typed payload delivery and native teardown completion are identical for local and ancestor actions.

## Reset navigation to the application root

Call `await router.resetToRoot()` to return to the app root. To send a result, use `await router.resetToRoot(payload: SaveResult.saved)`. Reset is available on `Router`.

- The root path, participating branches (including concurrent columns) and globals clear.
- Inactive pushes can survive in retained branches. Removing a container removes **all** its branches.
- A removed source or nothing to clear returns `false`, including when only inactive pushes remain. An accepted reset waits for native teardown.
- If the requesting route leaves, its handler lookup starts at its nearest surviving ancestor. A surviving branch root can handle the result. Calling from `rootRouter.root` removes routes without sending results.

## Return a value

Install the handler on a surviving ancestor. From the editor, call `await unwindRoute(payload: SaveResult.saved)`. Dismissing an enclosing route targets that route’s handler. Descendants removed along with it receive no separate notification.

```swift
.hooks {
  UnwindHandler(EditorRoute.self, expecting: SaveResult.self) { result in
    showToast(for: result)
  }
}
```

SwiftUI’s `dismiss()`, native Back and a swipe to dismiss can all trigger a payload-free handler. See [what happens when a route leaves](#what-happens-when-a-route-leaves) for the other ways a route can leave.

Native and explicit unwinds enter the matching handler before committing the path change, while the outgoing source is still live. If the handler suspends to do asynchronous work, the unwind can finish before that work completes. A presentation requested by the handler waits for unwind completion, then checks whether its captured source is still live and whether the route has an eligible declaration.

Overlapping requests that match the same handler for the same outgoing route share one callback entry. If an unwind is cancelled after its handler starts, a later retry can notify the handler again.

Handlers are found from the surviving landing scope toward the application root. Only the first matching handler receives the notification and payload. An inactive scope can receive the notification if it survives the unwind.

A payload-bearing `.current` request from a captured scope that has already left a live router returns `false` and warns in Release builds as well as Debug builds. The warning identifies the payload type and omits the value.

An outgoing scope stops participating when it leaves navigation, even if its view is retained for dismissal. Multiple `.hooks` modifiers compose handlers keyed by route and expected payload type. A `String` handler and an `Int` handler for the same route coexist; duplicating the `String` key warns and disables only that key until one declaration remains. A conflicting applicable key stops lookup, including fallback to ancestors. A different payload key does not shadow a matching ancestor handler.

For a provided payload, a handler for its exact type takes precedence in the receiving scope. Otherwise, one compatible typed handler may receive it through the same cast used by the typed builder. Multiple compatible types without an exact match warn and stop lookup instead of selecting by installation order.

`UnwindHandler(Route.self) { ... }` handles only payload-free requests, including native dismissal. It does not run for a provided payload, even when no typed handler matches. An optional `nil` passed through `unwind(payload:)` remains a typed optional payload; use the payload-free overload to request a payload-free unwind.

Next: [Branches](branches.md)

# Actions

An action represents user intent that should run in the scope captured by the receiving router. It can ask Departure to route first.

```swift
struct SaveDraftAction: Action {
  func attemptAction(in context: ActionContext) async throws(ActionInvocationError) {
    guard context.isRunning(in: EditorRoute.self) else {
      throw .reroute(EditorRoute())
    }

    // Save the draft.
  }
}
```

Run it through the router:

```swift
Task {
  await router.perform(SaveDraftAction())
}
```

`await router.perform(...)` returns `Void` after the initial dispatch. An interceptor can receive the action’s output or catch its error. Without an interceptor, failures are visible in optional debug logs.

Throwing `.reroute(route)` schedules a presentation and **at most one retry** in a separate task. Returning from `perform` does not mean that retry has finished.

The requesting scope must be live, including when another route covers it. External entry points can use `rootRouter.root.perform(...)`. Consumers decide when their app should dispatch actions.

## Intercept an action

Attach an interceptor to a route scope when it needs to wrap, replace, or observe a matching action.

```swift
.hooks {
  ActionInterceptor(SaveDraftAction.self) { invocation in
    do {
      try await invocation()
    } catch is CancellationError {
      // The action requested a route or its scope left navigation.
      return
    } catch {
      // Show a save error.
    }
  }
}
```

Calling `invocation()` runs the original action. Omitting it consumes the action—for example, after a confirmation prompt is declined. Only the scope captured by the receiving router participates in interception.

Multiple `.hooks` modifiers in the same scope compose distinct keys. An interceptor's key is its action type; an unwind handler's key includes its route and expected payload type, with a separate payload-free key. Duplicate keys warn and disable only that hook until one declaration remains. A conflicting interceptor consumes the request; it does not run the action without interception.

An outgoing scope's hooks stop participating as soon as the scope leaves navigation, even while its view remains alive for dismissal. Calling a retained invocation after its intercepting scope leaves navigation throws `CancellationError`.

## What happens on reroute

1. The original invocation throws `CancellationError` to the interceptor. Departure handles navigation. The interceptor can return without showing a save error.
2. Departure resolves the request as usual. If it reaches another visit, it waits for that destination to install. A rejected request or a removed target ends the attempt.
3. Departure dispatches the action through the reached scope’s interceptor, if any. This can be a global destination. An unrelated foreground screen never receives the retry. A second reroute ends the attempt.

A [route redirect](routing.md#resolve-guarded-routes-and-stop-at-equality) simply replaces the requested route. Only an action reroute arranges a retry.

Next: [Unwinding](unwinding.md)

# Global routes

Use a root-only `GlobalMap` to declare shared sheets and covers once. Every live route can request them, and Departure presents them above the foreground flow in the existing window.

## Declare shared destinations

```swift
let routes = RootRouteMap {
  Sheet(CheckoutRoute.self)
  GlobalMap {
    Sheet(SecondFactorRoute.self)
    Cover(PasscodeRoute.self, transition: .fade) {
      Sheet(PasscodeHelpRoute.self)
    }
  }
} destinations: {
  CheckoutFeature.destination
  SecondFactorFeature.destination
  PasscodeFeature.destination
  PasscodeFeature.helpDestination
}
```

`GlobalMap` accepts `Sheet`, `Cover`, and reusable `ModalRouteMap` values. Their children use ordinary declarations and feature maps. Global groups are accepted only in `RootRouteMap`; consumers need no extra presentation attachments. A destination creating a navigation stack still follows the usual `.routing()` placement rule. Sheets can use [compact adaptation](routing.md#choose-a-style-and-children) independently of global availability.

Call `await router.present(SecondFactorRoute())`. Departure uses the current foreground as the starting point for presentation. It can keep Checkout and its pushed screens in place even when a different live scope requested the challenge. Children such as Passcode Help belong to the global’s own flow.

## What stays on screen

| Event | Result |
| --- | --- |
| Switch exclusive branches under a global | The global stays in front. Dismissing it reveals the new selection. An outgoing branch’s modal can remain underneath while it hosts the global. |
| SwiftUI pops a push or dismisses a modal underneath | The same global visit and its children move to a surviving host. Captured unwind actions remain valid and find handlers along the new path. |
| Explicitly unwind an ancestor or reset to root | The global can leave along with the flow. |
| Present an equal global in the foreground ancestry | Reuse that visit and remove its descendants. |
| Present a new value for the current global | Replace that visit in its existing slot. |
| Present a different global | Present above the foreground. |

Global and local requests share the same presentation queue within a routing owner. A suspended local resolver can delay a global request. [Resolve guarded routes](routing.md#resolve-guarded-routes-and-stop-at-equality) describes how to keep time-sensitive presentations responsive.

Global route types cannot also be declared locally in the composed tree. Such collisions, duplicate global declarations, and conflicting destination builders report diagnostics and disable the ambiguous type. Registering a destination builder alone does not make a route global.

Older code may use `HighPriority` or `CriticalPriority`. Both are deprecated aliases of `GlobalMap`. They give no ordering or protection.

## Own navigation and dismissal rules

Consumers decide which navigation requests their app may send. Any live scope can issue presentations, actions, unwinds, and resets, including while another route covers it. A container or branch router addresses the flow beneath a global. To open a child declared inside the global, use the global destination's own router.

An explicit ancestor unwind or `resetToRoot()` can remove global presentations. A local presentation may crawl back through them to reach its declaration. `routePhase` describes navigation position and does not block commands. Gate those requests in app state, route resolution, action interceptors, or feature controls when the app requires a particular policy.

Destination implementations also control interactive dismissal. For example:

```swift
NavigationStack {
  PasscodeView()
    .routing()
}
.interactiveDismissDisabled()
```

This modifier controls native gestures; it does not restrict router commands. Departure reconciles native dismissal against the exact occurrence that left. The library supplies no dismissal-protection modifier or protected-route metadata.

## Dismiss and continue a flow

Use the ordinary captured dismissal action:

```swift
RouteDestination(PasscodeRoute.self) { _, context in
  Button("Unlock") {
    Task { await context.unwindRoute() }
  }
}
```

Dismissal actions retain exact instance identity. An old callback cannot close a replacement route. Await dismissal before continuing from a surviving router, and retain ordinary typed unwind handlers to receive results from shared authentication flows.

For notifications or deep links, keep a `RootRouter`. `rootRouter.root` captures the permanent app root; `rootRouter.current` captures the foreground scope at access time. Both may request globals. A stored scoped router never retargets after its source leaves navigation; removed scopes cannot issue commands.

## Inherit presentation configuration

Sheets, slide covers, and fade covers use the presenting SwiftUI hierarchy in the current window. In a map with global routes, Departure can host the first modal of an exclusive branch at its enclosing container so the native presentation stays mounted when the branch changes. Put environment values needed by those presentations on the container or above `WithRouter`. `RouteContext.environment` reads the destination's actual rendering environment.

A global uses an available outer host at its current modal level so it can stay mounted when a push beneath it pops. If the native host is dismissed, Departure presents the same route scope from the surviving host after teardown. SwiftUI can recreate the destination view during that transition, so state that must survive a host change belongs outside the presented view.

Presentation-scoped modifiers follow native SwiftUI rules. Departure leaves toolbar decisions to the system and does not copy window preferences or install device-specific overrides.

On UIKit, fade covers animate only opacity and complete native dismissal after the visible exit. Initial destination layout and toolbar placement do not inherit the fade animation; animations started by the destination remain available. On macOS, covers use native sheet presentation. Native presentation lifetime, source identity, and the shared transition coordinator remain independent of global availability.

Next: [Unwinding](unwinding.md) · [Sample app](../SampleApp/README.md)

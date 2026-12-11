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

`GlobalMap` accepts `Sheet`, `Cover`, and reusable `ModalRouteMap` values. Their children use ordinary declarations and feature maps. Global groups are accepted only in `RootRouteMap`; consumers need no extra presentation attachments. A destination creating a navigation stack still follows the usual `.routing()` placement rule. Sheets can use [compact adaptation](routing.md) independently of global availability.

Global requests use the same `await router.present(...)` API as local navigation. They preserve the invoking flow instead of crawling back to the catalog root. A single 2FA declaration can serve Checkout and Settings at different times; each presentation has its own route instance and state.

A global stays in the foreground when an exclusive branch changes, whether the change comes from the selection binding or a presentation targeting or discovering another branch. Dismissing the global reveals the new selection. If the global is stacked above a modal declared by the outgoing branch, that modal stays as its native presenter until the global leaves.

When SwiftUI pops a push or dismisses a sheet or cover beneath a global, Departure moves the existing global and its descendants to the surviving path. Its captured unwind stays valid and finds handlers from that path. Dismissing the global reveals the destination that now sits beneath it.

Global and local requests share the same presentation queue within a routing owner. A suspended local resolver can delay a global request. [Resolve guarded routes](routing.md#resolve-guarded-routes-and-stop-at-equality) describes how to keep time-sensitive presentations responsive.

An equal global already in foreground ancestry is reused and its descendants are removed. A new value for the current global replaces that occurrence in its existing slot. A different global presents above the foreground. Global availability does not make the destination a singleton or protect it from ordinary ancestor navigation.

Global route types cannot also be declared locally in the composed tree. Such collisions, duplicate global declarations, and conflicting destination builders report diagnostics and disable the ambiguous type. Registering a destination builder alone does not make a route global.

## Own navigation and dismissal rules

Consumers decide which navigation requests their app may send. Any live scope can issue presentations, actions, unwinds, and resets, including while another route covers it. A local request follows its requesting scope's ordinary lookup; it does not search a foreground global's child declarations on behalf of a covered caller. Use the destination's own router to request its declared children.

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

A global uses an available outer host in its current modal lane so it can stay mounted when a push beneath it pops. If the native host is dismissed, Departure presents the same route scope from the surviving host after teardown. SwiftUI can recreate the destination view during that transition, so state that must survive a host change belongs outside the presented view.

Presentation-scoped modifiers follow native SwiftUI rules. Departure leaves toolbar decisions to the system and does not copy window preferences or install device-specific overrides.

On UIKit, fade covers animate only opacity and complete native dismissal after the visible exit. Initial destination layout and toolbar placement do not inherit the fade animation; animations started by the destination remain available. On macOS, covers use native sheet presentation. Native presentation lifetime, source identity, and the shared transition coordinator remain independent of global availability.

Next: [Unwinding](unwinding.md) · [Sample app](../SampleApp/README.md)

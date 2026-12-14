# Routing

Follow a presentation in three steps. Departure [resolves the value](#resolve-guarded-routes-and-stop-at-equality), [finds the declaration](#find-the-nearest-eligible-declaration), then keeps, reveals or creates a visit. The caller supplies the value. The winning declaration determines the presentation style.

To open another screen from the same flow, [present the sibling directly](#present-a-sibling-by-crawling-back). To dismiss a flow or deliver a result, [unwind](unwinding.md).

## Supply a destination from a feature

```swift
// Domain module
import Departure
public struct SettingsRoute: Route {
  public init() {}
}

// SettingsFeature module
import Departure
import Domain
import SwiftUI

@MainActor
public enum SettingsFeature {
  public static let destination = RouteDestination(SettingsRoute.self) { _, context in
    SettingsView(close: context.unwindRoute)
  }
}
```

In the app target, declare the route type and supply the feature builder through `destinations:`.

```swift
RootRouteMap {
  Sheet(SettingsRoute.self)
} destinations: {
  SettingsFeature.destination
}
```

The domain module owns the route. The feature supplies the view. Departure binds the builder when the root is installed and evaluates it later in the destination’s context.

## Compose destination bindings

A feature map can describe routes implemented by other modules and supply only its own builders. The enclosing map can complete the missing bindings. Here the settings view supplies a stack with `.routing()` inside it so it can push the profile.

```swift
let settings = RouteMap {
  Sheet(SettingsRoute.self) {
    Push(ProfileRoute.self)
  }
} destinations: {
  SettingsFeature.destination
}

let routes = RootRouteMap {
  settings
} destinations: {
  ProfileFeature.destination
}
```

`RouteDestinations` combines typed builders and other collections. It accepts conditionals and loops.

```swift
let destinations = RouteDestinations {
  ProfileFeature.destination
  SettingsFeature.destinations
}
```

The root collects builders from every map, including inactive branches and unpresented children. One feature can supply another feature’s builder. The order of contributions gives no feature priority.

| Map configuration | What happens |
| --- | --- |
| A builder exists without a declaration | The route stays unavailable. A declaration gives the route a place to appear. |
| A declaration has no builder | Departure warns at setup. A matching request stops before changing the path or selection. |
| Several maps contribute the same `RouteDestination` value or copies of it | They share one builder. Constructing a second value creates a distinct builder even if the closures look identical. |
| Two distinct builders serve one route type | The type is disabled across the whole root map. |
| Two declarations of one type share a scope | That key conflicts in this scope. Lookup stops there. |
| Different local scopes declare the same type | Each placement can choose its own style and children. All share the builder. |
| A type is both global and local | Both uses conflict, even if the local declaration is nested inside a global. |

## Choose a style and children

```swift
RootRouteMap {
  Push(ProfileRoute.self)
  Replace(MessageRoute.self) {
    Push(AttachmentRoute.self)
  }
  Sheet(SettingsRoute.self)
  Cover(OnboardingRoute.self, transition: .fade)
} destinations: {
  ProfileFeature.destination
  MessageFeature.destinations
  SettingsFeature.destination
  OnboardingFeature.destination
}
```

| Declaration | Presentation |
| --- | --- |
| `Push` | Pushes in an explicitly supplied navigation stack. |
| `Replace` | Changes the declaring scope's selected content without a Back entry. |
| `Sheet` | Presents a sheet, optionally adapting to a cover in compact size classes. |
| `Cover` | Presents a cover, using `.slide` by default or `.fade`. |

All four declarations take a route type and optional children. Put builders in `destinations:`. Changing a replacement clears its descendants and keeps other branch paths. On iOS, covers use the existing window. On macOS, covers appear as sheets.

On iOS, use `compactAdaptation: .cover` for a full-screen presentation when either size class of the presenter is compact.

```swift
Sheet(SettingsRoute.self, compactAdaptation: .cover) {
  Push(AdvancedSettingsRoute.self)
}
```

The default `.none` keeps the sheet. With `.cover`, the effective style changes to `.cover(.slide)` in a compact layout, including a narrow iPad window. The declaration, children and route identity stay the same. Local and global sheets follow the same rule.

Reusable `RouteMap` values compose in ordinary builders. `ModalRouteMap` composes sheets and covers and can supply destination builders. A root-only `GlobalMap` accepts modal declarations and modal maps; its entries' children accept ordinary declarations and maps. Global entries are available from every live scope. See [global routes](global-routes.md).

## Connect pushes to a navigation stack

Put `.routing()` on the root content **inside** a stack that your root view or destination creates.

```swift
WithRouter(routes: appRoutes) {
  NavigationStack {
    RootView()
      .routing()
  }
}
```

Use the same placement in a sheet or cover destination, including stacks that bind their own path or declare native value destinations. `WithRouter` and `RouteView` bind scopes automatically, but an outside modifier cannot install a push destination inside a stack created by its content. On iOS, a push requested from that outside automatic host logs a Departure warning showing the required placement.

A pushed destination already inside its parent's stack can declare push children without calling `.routing()`. Its automatic host uses the surrounding stack. `NavigationStack { WithRouter(routes: appRoutes) { RootView() } }` also uses the surrounding stack. Sheet and cover destinations without push children do not need a stack.

The map decides which scope owns a destination. A **host** is the place where SwiftUI displays it. If SwiftUI replaces the host, the existing visit keeps its identity. A dismissal from the old host cannot close the visit on its replacement.

- Use `.routing()` to give a scope an explicit host. It takes precedence over the automatic host. When it leaves, the automatic host can take over again.
- Use `.routing(branch: $selection)` on a branch container. This supplies an explicit host and connects the selection binding. Put `.routing(branchValue)` on each branch’s content to enter its own scope. See [Branches](branches.md).
- Keep one explicit host per scope. If two compete, Departure reports the conflict and disables presentation until one remains. A plain `.routing()` never takes ownership of a selection binding.

If you request a push before the automatic host joins its stack, Departure can display the pending push when the stack appears. You do not need to retry. Stack placement only affects pushes.

## Use destination context

The builder receives route data and a `RouteContext` for this visit.

```swift
RouteDestination(EditorRoute.self) { route, context in
  EditorView(
    documentID: route.documentID,
    close: context.unwindRoute,
    presentation: context.presentation
  )
}
```

`context.router` and `context.unwindRoute` belong to this destination's scope. `context.presentation` is a supported shortcut to the same `RoutePresentation` value as `context.environment.routePresentation`. It reports the effective style and enclosing modal state, and refreshes when size classes change. Views can read the same value with `@Environment(\.routePresentation)`. The `RoutePresentationState` name is an equivalent type alias.

The older `.style`, `.compactAdaptation`, and `.isGlobal` accessors remain available as deprecated compatibility shims. `.style` and `.compactAdaptation` retain the declared metadata, so an adapted sheet still reports `.sheet` through `.style`; use `.effectivePresentationStyle` for its current appearance. Replace `.isGlobal` with `.isGlobalRoute`.

Departure reevaluates the builder with a fresh `context.environment` as the environment changes. Retained copies of the context are snapshots. Read the environment in the view to follow later updates.

## Read live presentation state

Departure supplies `routePresentation` to each destination and its children.

```swift
struct EditorView: View {
  @Environment(\.routePresentation) private var presentation

  var body: some View {
    EditorContent()
      .toolbar {
        if presentation.isWithinSheetRoute {
          Button("Done") { /* close the editing flow */ }
        }
      }
  }
}
```

- `effectivePresentationStyle` reports the current destination's `.push`, `.replace`, `.sheet`, or `.cover(transition)` style. A sheet adapted to a cover reports `.cover(.slide)`. On macOS, covers use native sheets and report `.sheet`.
- `isWithinSheetRoute` follows the nearest enclosing Departure modal. Pushes, replacements, and branches inherit it. A cover, including an adapted sheet, sets it to `false`; a nested sheet sets it to `true` again.
- `isGlobalRoute` identifies this destination occurrence. A local screen pushed inside a global sheet reads `false`.

The value updates when presentation size classes change, including for screens pushed inside an adapting sheet. Read it with `@Environment` to follow updates; a stored copy is a snapshot. Outside Departure destinations, the style is `nil` and both flags are `false`.

## Customize presentations across the routing tree

Pass a SwiftUI `ViewModifier` as `presentationModifier:` on `WithRouter` to apply it to every routed destination, including global routes and destinations in branches. Apply modifiers to the application root and branch roots directly.

```swift
extension EnvironmentValues {
  @Entry var usesSheetChrome = false
}

struct AppRoutePresentationModifier: ViewModifier {
  @Environment(\.routePresentation) private var presentation

  func body(content: Content) -> some View {
    content.environment(\.usesSheetChrome, presentation.effectivePresentationStyle == .sheet)
  }
}

WithRouter(routes: routes, presentationModifier: AppRoutePresentationModifier()) {
  AppView()
}
```

The modifier reads the destination's live presentation state. Both `context.environment.usesSheetChrome` in the destination builder and `@Environment(\.usesSheetChrome)` in its view receive the value. An adapted cover and a push within a sheet both receive `false` in this example. Use `isWithinSheetRoute` to include pushes and replacements within a sheet.

## Present a sibling by crawling back

Suppose the current path is `A → B → C`. A declares B, and B declares pushes for both C and D. The enclosing root map supplies builders for all four types.

```swift
let routes = RouteMap {
  Push(A.self) {
    Push(B.self) {
      Push(C.self)
      Push(D.self)
    }
  }
}
```

From C, use a single call.

```swift
await router.present(D())
```

Departure looks for D at C, then finds it at B. It keeps the existing B, removes C and pushes D. The path is now **`A → B → D`**. The request can finish after C leaves because B owns the push. [Try it in the sample app](../SampleApp/README.md) with **Authentication push** followed by **Root settings push**.

Skip the explicit `unwind`. Departure checks that D can be presented before removing C, so a missing declaration leaves C in place. Removing C as part of presentation skips C’s unwind handler. Unwinding C manually would also invalidate the router captured by C.

The declaration determines what changes on screen. If B declares D as a sheet instead, the sheet can appear over the pushed C and leave it in the stack.

## Find the nearest eligible declaration

Departure looks up the **resolved route type**. A [global](global-routes.md) uses the root catalog and presents above the foreground. For a local route, follow these steps.

1. Start at the caller’s live scope and walk toward the root. When reaching a container on the caller’s own path, check its selected branch’s current local destination, then the selected branch root, then the container. A sibling’s push history stays private.
2. If the walk found nothing, check direct branch roots at each enclosing container, nearest first. Prefer a selected match. A single other match reveals that branch automatically. A tie stops the request with a warning.
3. At any step, a conflict stops lookup. Missing builders also stop the request. Departure leaves the current path intact.

**Explicit targeting changes the starting point.** `router.branch(id)` starts at that branch’s current local endpoint and searches its ancestry. It skips discovery in siblings. Common ancestors remain eligible. Chain `branch(...)` for nested containers. See [branch examples](branches.md#target-a-branch).

Branches share one sheet or cover at each modal level. Presenting a modal from a branch root replaces the current modal at that level and keeps pushed content. Presenting from inside a sheet or cover can add another level.

## Resolve guarded routes and stop at equality

```swift
struct ProtectedSettingsRoute: Route {
  let isLoggedIn: Bool
  func resolveRoute() async -> RouteResolution {
    isLoggedIn ? .allow : .reroute(LoginRoute())
  }
}
```

The default resolver returns `.allow`. Use `.drop` to stop the request or `.reroute(otherRoute)` to resolve another value in the same request. The redirect replaces the requested value. For example, after redirecting to Login the app decides when to request Settings again. An [action reroute](actions.md) has its own one-retry rule.

### What `await present` guarantees

- **While resolving**, one caller owns the resolver through the entire chain. Only the newest request waiting to start survives. A superseded waiter never runs its resolver. Globals share this queue. An independent unwind can proceed during resolution.
- **Before acceptance**, Departure checks the live source, declaration, builder and branch eligibility. A missing, conflicting or dropped route leaves an older accepted insertion alone.
- **After acceptance**, the matched presenter can finish even if crawlback removes the caller. A newer request may resolve during native teardown or a branch switch. A slow resolver or a no-op that leaves selection unchanged preserves the pending insertion. A newer accepted replacement can supersede it. Cancelling a pending insertion leaves any committed removal intact.
- **On return**, the request has finished, including any required teardown and waiting for the presenting host. `present` returns `Void`. A dropped or cancelled request also returns. SwiftUI may still need to mount or animate the destination. Use the destination’s `.task` for work that needs its view.

`resolveRoute()` is async and runs in the caller’s task. It can await an app decision. Keep redirect chains finite and respect cancellation, especially around network work. Departure checks cancellation between redirects. A suspended resolver holds its turn until it returns. Return `.reroute` to redirect within a resolver. Awaiting a second `present` on the same owner from inside the resolver would wait for the turn you already hold.

### When an equal route is reused

Departure first finds the declaration, then compares values using `Equatable`. The default `Route.id` identifies the type. It does not decide reuse. For a local declaration, Departure compares the visit in that presenter’s matching slot. For a global, it looks along the foreground ancestry.

| Match | Result |
| --- | --- |
| Equal value at the current placement with no screen to remove | Keep the current visit. |
| Equal value at the matched placement with screens above it | Reveal that visit and remove the descendants on the affected path. |
| Equal value at a different placement | Follow the matched declaration. A push cannot satisfy a sheet or replacement declared elsewhere. |
| Unequal value or a route without `Equatable` | Create a new visit when accepted. |

Reusing a visit keeps its original route value. Include a field in equality if changing it should create a fresh visit. SwiftUI can recreate a view when the host changes. Presentation-driven removal skips unwind handlers, including crawlback, reuse and replacement.

## Observe route phase

Read `@Environment(\.routePhase)` to check whether a scope is an endpoint of a participating path in the current modal subtree. Concurrent branches can each have an active endpoint. A modal makes scopes outside its subtree inactive.

Live membership and phase answer different questions. Live scopes may issue commands, including inactive ancestors and unselected branches. Removed scopes cannot. Neither command eligibility nor phase requires a mounted host, and phase does not imply focus or physical visibility.

Next: [Actions](actions.md) · [Unwinding](unwinding.md)

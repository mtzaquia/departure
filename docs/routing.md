# Routing

A map describes where route values can be presented. `router.present(...)` resolves the value, finds the nearest eligible declaration, and coordinates the transition.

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

Declare the route type in the map, then supply the feature builder through `destinations:`:

```swift
RootRouteMap {
  Sheet(SettingsRoute.self)
} destinations: {
  SettingsFeature.destination
}
```

No fallback view or retroactive conformance is needed. Builders are bound when the root is installed; their views are built later in the destination's own context.

## Compose destination bindings

A feature map can describe routes implemented by other modules and supply only its own builders. The enclosing map completes the missing bindings:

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
  ProfileFeature.destinations
}
```

`RouteDestinations` composes individual typed builders and other destination collections, including conditionals and loops:

```swift
let destinations = RouteDestinations {
  ProfileFeature.destination
  SettingsFeature.destinations
}
```

All destination contributions from the composed tree form one catalog when the root is installed, including contributions from inactive branches and unpresented destination children. Each route type accepts one destination value. Reusing that value, its copies, or a collection containing it is allowed. Distinct values for the same type report a diagnostic and disable that binding throughout the tree, regardless of composition order. There is no map-specific override precedence. Collections retain entries without evaluating view builders.

A registered builder does not declare a route or expand route discoverability. Missing builders are diagnosed during root installation. Requests matching an unbound declaration leave navigation unchanged and do not fall back to another declaration of that type.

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

All four declarations accept route types and optional child declarations. View builders belong in `destinations:`. Destinations explicitly construct stacks when needed. A replacement clears its descendants and keeps other branch paths. Fade covers use the presenting SwiftUI hierarchy in the existing window, with staged native completion.

Use `compactAdaptation: .cover` when the same sheet should fill a compact presentation, such as an iPhone, and remain a sheet in a regular presentation, such as an iPad:

```swift
Sheet(SettingsRoute.self, compactAdaptation: .cover) {
  Push(AdvancedSettingsRoute.self)
}
```

The default is `.none`, keeping sheet presentation in compact size classes. `.cover` uses the system's slide-up presentation with no transition parameter. Adaptation follows either of the presenter's compact size classes, including compact iPad windows; it does not inspect the device type or change the route tree. The `routePresentation` environment value reports `.cover(.slide)` while adapted and updates as size classes change. Local and global sheets use the same behavior.

Reusable `RouteMap` values compose in ordinary builders. `ModalRouteMap` composes sheets and covers and can supply destination builders. A root-only `GlobalMap` accepts modal declarations and modal maps; its entries' children accept ordinary declarations and maps. Global entries are available from every live scope. See [global routes](global-routes.md).

## Connect pushes to a navigation stack

Put `.routing()` on the content **inside** a stack that your root view or destination creates:

```swift
WithRouter(routes: appRoutes) {
  NavigationStack {
    RootView()
      .routing()
  }
}
```

Use the same placement in a sheet or cover destination, including stacks that bind their own path or declare native value destinations. `WithRouter` and `RouteView` bind scopes automatically, but an outside modifier cannot install a push destination inside a stack created by its content. On iOS, a push requested from that outside automatic host logs a Departure warning showing the required placement.

A pushed destination already inside its parent's stack can declare push children without calling `.routing()`: its automatic host uses the surrounding stack. `NavigationStack { WithRouter(routes: appRoutes) { RootView() } }` also uses the surrounding stack. Sheet and cover destinations without push children do not need a stack.

The map decides which scope owns a destination. A **host** is the place where SwiftUI displays it. If SwiftUI replaces the host, the existing visit keeps its identity. A dismissal from the old host cannot close the visit on its replacement.

- Use `.routing()` to give a scope an explicit host. It takes precedence over the automatic host. When it leaves, the automatic host can take over again.
- Use `.routing(branch: $selection)` on a branch container. This supplies an explicit host and connects the selection binding. Put `.routing(branchValue)` on each branch’s content to enter its own scope. See [Branches](branches.md).
- Keep one explicit host per scope. If two compete, Departure reports the conflict and disables presentation until one remains. A plain `.routing()` never takes ownership of a selection binding.

If you request a push before the automatic host joins its stack, Departure can display the pending push when the stack appears. You do not need to retry. Stack placement only affects pushes.

## Use destination context

The builder receives route data and `RouteContext`:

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

`context.environment` contains the values supplied to the destination and refreshes when they change. The builder can choose wrapping content directly using that context.

## Read live presentation state

Departure automatically supplies `routePresentation` to each destination and its children:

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

Suppose the current path is `A → B → C`. A declares B, and B declares pushes for both C and D.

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

Departure looks for D at C, then finds it at B. It keeps the existing B, removes C and pushes D. The path is now **`A → B → D`**. The request can finish after C leaves because B owns the push.

Skip the explicit `unwind`. Departure checks that D can be presented before removing C, so a missing declaration leaves C in place. Removing C as part of presentation skips C’s unwind handler. Unwinding C manually would also invalidate the router captured by C.

The declaration determines what changes on screen. If B declares D as a sheet instead, the sheet can appear over the pushed C and leave it in the stack.

## Find the nearest eligible declaration

A global request uses the root catalog and presents above the foreground flow. For local requests, Departure searches the caller and its enclosing scopes, nearest first. A branch container and overlays on its path can address the selected branch's current destination, then the selected branch root, before the container itself. A caller in another branch can discover only the branch's root declarations.

If that search finds nothing, Departure checks branch roots at each enclosing container, nearest first. A selected match wins. One other matching branch opens automatically, even before its view mounts. If multiple branches tie, Departure reports the ambiguity and leaves navigation unchanged. Use `router.branch(...)` to choose one explicitly. An explicit target never falls back to siblings.

Duplicate route types at one scope disable that key and stop lookup. Duplicate branch values disable that branch. Other declarations remain available.

Branches share one sheet or cover at each modal level. Presenting a modal from a branch root replaces the current modal at that level and keeps pushed content. Presenting from inside a sheet or cover can add another level. See [Branches](branches.md).

## Resolve guarded routes and stop at equality

```swift
struct ProtectedSettingsRoute: Route {
  let isLoggedIn: Bool
  func resolveRoute() async -> RouteResolution {
    isLoggedIn ? .allow : .reroute(LoginRoute())
  }
}
```

Resolution may `.allow`, `.reroute`, or `.drop`. Departure resolves every rerouted value in the same request. Keep reroute chains finite. A cycle holds the presentation queue until the requesting task observes cancellation.

A routing owner resolves one request at a time across its branches and `GlobalMap`. For example, a passcode cover requested while a deep-link resolver awaits a network response waits for its turn in the same queue. Only the latest waiting attempt is retained. An attempt superseded before admission returns without resolving. Independent unwinds can complete while a resolver is suspended.

Keep `resolveRoute()` short and make the routing decision from available state. Do network requests and other slow preparation before calling `present` so they can run without occupying the presentation queue. If a resolver must await external work, bound that wait in app code. Resolution runs in the caller's task and retains its task-local values. Departure checks cancellation between reroutes. If a resolver is suspended when its caller cancels, the resolver must return before Departure can release its turn.

An accepted presentation can wait for native teardown or its parent host while a newer request resolves. The newer request supersedes it only after resolution and validation against the live navigation tree. A dropped or otherwise rejected request leaves the accepted insertion pending. If the accepted presentation is ready while the newer request is still resolving, it inserts first. `await router.present(...)` completes after insertion, reuse, or rejection, without waiting for SwiftUI to display the destination.

Make a route `Equatable` when its value identifies a destination. Departure chooses the declaration first, then compares values. An equal visit at that declaration keeps its identity. If another screen is above it on the path, Departure unwinds back to it. Routes without `Equatable` create a new visit on each accepted presentation.

For example, the root might push `Profile(userID: 42)` while an editor presents the same value in a sheet. A request from the root uses the push declaration, even while the sheet is visible. The same rule applies to `Replace`. An equal push elsewhere cannot satisfy a replacement.

Removal performed to present a route does not invoke unwind handlers. This includes ancestor crawlback, equality reuse, and replacement. The retained equal destination keeps its existing route value and view instance.

## Observe route phase

Read `@Environment(\.routePhase)` to determine whether a scope is a current endpoint of a participating path in the current modal subtree. Concurrent branches may each have an active endpoint. A shared modal makes scopes outside its subtree inactive; scopes outside that subtree and removed scopes are inactive.

Live membership and phase answer different questions. Live scopes may issue commands, including inactive ancestors and unselected branches. Removed scopes cannot. Neither command eligibility nor phase requires a mounted host, and phase does not imply focus or physical visibility.

Next: [Actions](actions.md) · [Unwinding](unwinding.md)

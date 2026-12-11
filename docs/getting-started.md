# Getting started

Departure separates domain route data, feature destination builders, and a persistent map. Views connect presentation to their mapped scope.

## Define route data and a destination

```swift
import Departure
import SwiftUI

struct ProfileRoute: Route, Equatable {
  let userID: String
}

@MainActor
enum ProfileFeature {
  static let destination = RouteDestination(ProfileRoute.self) { route, context in
    ProfileView(userID: route.userID, close: context.unwindRoute)
  }
}
```

`RouteDestination` associates the route type with a view builder. The route can live in a Domain module; the feature imports it without adding a conformance or extension to the domain type.

## Compose the map

```swift
let profileRoutes = RouteMap {
  Push(ProfileRoute.self)
} destinations: {
  ProfileFeature.destination
}

let appRoutes = RootRouteMap {
  profileRoutes
  Sheet(SettingsRoute.self) {
    Push(AdvancedSettingsRoute.self)
  }
} destinations: {
  SettingsFeature.destination
  SettingsFeature.advancedDestination
}
```

A nested builder declares routes available in that destination's scope. Inserting a `RouteMap` contributes its definitions without introducing another scope. Definitions are fixed for the routing owner's lifetime; view rebuilds do not add or remove them.

Feature maps can supply some or all of their destination builders. All contributions form one catalog for the complete root tree, and the root can supply missing destinations. Reusing the same destination value across maps is allowed. Distinct values for one route type conflict throughout the tree; no map overrides another. Binding runs when the root is installed, before views mount. Missing builders report diagnostics and block presentation through their declarations without changing navigation.

## Bind views and request routes

```swift
WithRouter(routes: appRoutes) {
  NavigationStack {
    HomeView()
      .routing()
  }
}

// In HomeView:
@Environment(\.router) private var router

Button("View profile") {
  Task { await router.present(ProfileRoute(userID: "42")) }
}
```

`WithRouter` binds the root automatically. Every destination receives its own bound scope. For pushes, explicitly provide a `NavigationStack` and apply `.routing()` to its root content inside the stack. Automatic scope binding does not place presentation inside your navigation container.

When SwiftUI installs a `WithRouter` without an explicit `RootRouter`, Departure creates its router and compiles the map once for that view identity. Parent updates keep the original map and navigation state. If you supply a `RootRouter`, keep it stable across updates. It keeps the first map it receives.

Use `.routing()` inside a custom container when it should own presentation or capture environment values applied within that container. It uses the same scope and takes precedence over automatic wiring.

Sheets, covers, and replacements require a stack only when their content needs one. Departure never adds a navigation container to a destination.

An environment router captures the view's scope. Stored copies retain that origin and become inactive when it leaves the graph. Outside `WithRouter`, commands do nothing.

For deep links and notifications, keep an explicit owner and capture the application root when issuing navigation:

```swift
@State private var rootRouter = RootRouter()
WithRouter(routes: appRoutes, router: rootRouter) { HomeView() }
await rootRouter.root.present(ProfileRoute(userID: "42"))
```

`RootRouter` owns the container. `Router` is a weak scope-bound handle; a saved copy does not retarget itself after suspension or removal.

`root` captures the permanent application root. `current` captures the foreground scope. Both may request [global routes](global-routes.md). Consumers control their navigation and dismissal rules.

Next: [Routing](routing.md)

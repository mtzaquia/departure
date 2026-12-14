# Getting started

The [five-minute start](../README.md#five-minute-start) opens a sheet. Here is a complete push example with two entry points. A button opens a profile from the current view. An incoming URL uses the application root.

## Set up the map and stack

Use `ProfileRoot` as your window’s content. The URL example assumes the app has registered `profiles` as a URL scheme.

```swift
import Departure
import SwiftUI

struct ProfileRoute: Route, Equatable {
  let userID: String
}

@MainActor
enum ProfileFeature {
  static let routes = RouteMap {
    Push(ProfileRoute.self)
  } destinations: {
    RouteDestination(ProfileRoute.self) { route, context in
      VStack {
        Text("Profile \(route.userID)")
        Button("Close") {
          Task { await context.unwindRoute() }
        }
      }
    }
  }
}

struct ProfileRoot: View {
  @State private var owner = RootRouter()
  private let routes = RootRouteMap { ProfileFeature.routes }

  var body: some View {
    WithRouter(routes: routes, router: owner) {
      NavigationStack {
        ProfileList().routing()
      }
    }
    .onOpenURL { url in
      guard url.scheme == "profiles", url.host == "user",
            let id = url.pathComponents.dropFirst().first else { return }
      Task { await owner.root.present(ProfileRoute(userID: id)) }
    }
  }
}

struct ProfileList: View {
  @Environment(\.router) private var router

  var body: some View {
    Button("View profile") {
      Task { await router.present(ProfileRoute(userID: "42")) }
    }
  }
}
```

Tap **View profile** or open `profiles://user/42`. Both requests reach the same push declaration. Opening that URL again while profile 42 is current keeps the existing visit because the route is `Equatable`. Opening profile 43 from the root replaces the old profile at that position.

## Choose a router

| Where the command starts | Handle | What it captures |
| --- | --- | --- |
| A SwiftUI view | `@Environment(\.router)` | The view’s surrounding scope. Outside `WithRouter` the handle is inactive. |
| A destination builder | `context.router` | This particular visit. `context.unwindRoute` dismisses it. |
| A URL or notification | `owner.root` | The permanent application root. It can reach root declarations and eligible branch entries. |
| Work that should start at the front | `owner.current` | The foreground scope at the moment you read the property. |
| A particular tab or column | `router.branch(id)` | The nearest enclosing branch container and the requested branch. |

A `Router` is a weak handle. Saving `owner.current` captures one scope. Read it again when you need the new foreground. A removed visit cannot issue another command. A [branch handle](branches.md#target-a-branch) can outlive the requesting visit while its container survives.

## Know what stays fixed

- `WithRouter` adopts the first map for its view identity. Omit the explicit `RootRouter` if all navigation starts inside the view hierarchy. When supplying one, keep it stable. It keeps its first map across updates.
- A `RouteMap` contributes declarations to the receiving scope. Inserting a map creates no screen. Builders from the entire root form [one destination catalog](routing.md#compose-destination-bindings). A builder can come from a different module than its route.
- `WithRouter` and routed destinations bind their scopes automatically. If that content creates a `NavigationStack`, put `.routing()` on the root content **inside** it. An already-pushed view can use the surrounding stack. Sheets and covers need a stack only for their own navigation.

Continue with [Routing](routing.md) or [Branches](branches.md).

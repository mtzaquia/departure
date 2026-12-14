# 🛫 Departure

[![Tests](https://github.com/mtzaquia/departure/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/mtzaquia/departure/actions/workflows/tests.yml)
[![Swift 6.3](https://img.shields.io/badge/Swift-6.3-orange.svg)](https://www.swift.org/)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-blue.svg)](https://github.com/mtzaquia/departure/blob/main/Package.swift)
![Class A](https://img.shields.io/badge/class-A-gold)

<a href="https://www.buymeacoffee.com/mtzaquia" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me a Coffee" style="height: 30px !important;" ></a>

`Departure` is a SwiftUI routing framework with composable route maps and scoped navigation.

A route is a value. A map says where that value can appear. A destination builder turns it into a view. Call `await router.present(route)` from the screen that wants to navigate. Departure finds the declaration and makes the necessary path changes.

- Push, replace, sheet, and cover destinations.
- Keep domain routes independent of feature views.
- Preserve independent paths in tabs and concurrent split columns.
- Resolve guarded routes, intercept actions, and return unwind payloads.
- Share global sheets and covers through one root declaration.

```swift
let routes = RootRouteMap {
  Sheet(SettingsRoute.self) {
    Push(AdvancedSettingsRoute.self)
  }
} destinations: {
  SettingsFeature.destination
  SettingsFeature.advancedDestination
}
```

## Install

Use Swift 6.3 or later with iOS 17+ or macOS 14+. Add Departure to your package dependencies and link the `Departure` product to the target that imports it.

```swift
dependencies: [
  .package(url: "https://github.com/mtzaquia/departure.git", from: "3.3.2"),
]
```

These guides describe this checkout. For the published version, see the [3.3.2 documentation](https://github.com/mtzaquia/departure/tree/v3.3.2).

## Five-minute start

Create route data and its destination, then pass the map to `WithRouter`.

```swift
import Departure
import SwiftUI

struct SettingsRoute: Route, Equatable {}

@MainActor
enum SettingsFeature {
  static let destination = RouteDestination(SettingsRoute.self) { _, context in
    Button("Done") {
      Task { await context.unwindRoute() }
    }
  }
}

@main
struct ExampleApp: App {
  private let routes = RootRouteMap {
    Sheet(SettingsRoute.self)
  } destinations: {
    SettingsFeature.destination
  }

  var body: some Scene {
    WindowGroup {
      WithRouter(routes: routes) { HomeView() }
    }
  }
}

struct HomeView: View {
  @Environment(\.router) private var router

  var body: some View {
    Button("Settings") {
      Task { await router.present(SettingsRoute()) }
    }
  }
}
```

Tap **Settings** to present the sheet. **Done** closes that exact visit. `WithRouter` installs the map once and supplies a scoped router to the views inside it.

## Which call should I make?

| Goal | Start with |
| --- | --- |
| Show a destination declared here or by an ancestor | `await router.present(route)` |
| Choose a particular tab or split column | `await router.branch(tab).present(route)` |
| Close this destination | `@UnwindRoute private var close` and `await close()` |
| Close the enclosing sheet or cover, including its pushed screens | `await router.unwind(.nearestModal)` |
| Start from an external event | Keep a `RootRouter` and choose [the root or foreground](docs/getting-started.md#choose-a-router) |

**Present a sibling in one call.** If B declares pushes for C and D, calling `await router.present(D())` from C takes `A → B → C` to `A → B → D`. Departure [crawls back to B automatically](docs/routing.md#present-a-sibling-by-crawling-back). Unwinding C first would invalidate C’s router.

**Put the host inside the stack.** When a root or destination creates its own stack for pushes, use `NavigationStack { HomeView().routing() }`. A screen already pushed into that stack can use its automatic host. See [push host placement](docs/routing.md#connect-pushes-to-a-navigation-stack).

## Documentation

- [Navigation model](CONTEXT.md) — follow a path through tabs, pushes, and sheets.
- [Getting started](docs/getting-started.md) — maps, destinations, and view bindings.
- [Routing](docs/routing.md) — lookup, presentation styles, context, and guarded routes.
- [Actions](docs/actions.md) — route-aware work and interception.
- [Unwinding](docs/unwinding.md) — dismissing flows and returning values.
- [Branches](docs/branches.md) — tabs, concurrent columns, and replacement selections.
- [Global routes](docs/global-routes.md) — shared declarations and consumer-owned dismissal rules.
- [Diagnostics](docs/diagnostics.md) — trace the adopted map and routing decisions.
- [LLM guide](llms.txt) — routing decisions and source references for coding assistants.
- [Design history](docs/specs/README.md) — current implementation notes and archived proposals.

## Sample app

Open `SampleApp/SampleApp.xcodeproj` and run `SampleApp`. The [sample walkthrough](SampleApp/README.md) covers tabs, split columns, actions, typed results and shared authentication flows.

## License

Copyright (c) 2026 @mtzaquia

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

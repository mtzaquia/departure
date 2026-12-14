# Departure navigation

A map describes where the app can go. A navigation tree records where it has gone. Each `RootRouter` owns one tree.

## Five concepts

| Concept | Meaning |
| --- | --- |
| Route | A value describing a destination, such as a profile for a particular user. |
| Map | Declarations that say where each route can appear, how to present it, and which routes are available inside it. |
| Scope | A position in the tree. The app root, each branch root, and each presented destination have their own scope. |
| Router | A handle for issuing commands from a scope. |
| Branch | A named path with its own history, such as a tab or a split column. |

## From a map to a visit

A declaration says **where and how** a route can appear. A destination builder says **what to show**. For example, Home can push a profile and Wallet can show it in a sheet. The two declarations share one profile builder.

Departure assembles the map in two steps before presenting anything.

1. **Collect the destination catalog.** A builder from any nested map or inactive branch can supply the whole app. Reusing the same builder is fine. Distinct builders for one route type disable that type across the map.
2. **Compile each scope.** Declaring a type twice in one scope disables it there. Declaring it both globally and locally disables it everywhere. Children of a global are local to its flow.

Composing a map adds its declarations to the receiving scope. An explicit map ID labels that scope. Including the same map in two tabs creates two distinct placements. Two visits to one placement share its compiled definitions. Each visit gets its own scope and branch history.

## Follow one path

Imagine an app with Home and Wallet tabs. Home has pushed a profile. Wallet has pushed a transaction, opened a receipt sheet and pushed a preview inside the sheet.

```text
App root
  ├─ Home   → Profile
  └─ Wallet → Transaction → Receipt (sheet) → Preview
```

The app root and each branch root start a path. Each arrow continues the same path. Receipt starts a new modal level while remaining on Wallet’s path.

- Unwinding Preview reveals Receipt.
- Unwinding the nearest modal from Preview removes Receipt and Preview together.
- Switching to Home dismisses Wallet’s local sheet and retains Transaction. Returning to Wallet reveals Transaction.
- Removing a destination that owns branches removes all of those branches, including inactive ones.

A `Branches` group selects the first valid branch by default. A single SwiftUI binding can connect the container to the app’s selection. Exclusive branches participate one at a time. With `concurrent: true`, several branches can participate together. Both modes share one sheet or cover at each modal level.

## Know which scope receives a command

`rootRouter.root` captures the permanent app root. `rootRouter.current` captures the foreground scope at the time of access. An environment router captures the surrounding scope. Each visit has its own identity, even when two route values compare equal. A removed visit’s router cannot accidentally navigate from its replacement.

`router.branch(id)` targets a branch of the nearest enclosing container. It stays tied to that container, so it can still reach the branch after the screen that requested it has closed.

A **live** scope is still connected to the app root. An **active** scope is an endpoint of a participating path within the current modal subtree. A covered parent can still issue commands. A view finishing its dismissal can already have lost that ability.

## Present and unwind

When you call `present`, Departure makes three decisions.

1. **Resolve the value.** Await `resolveRoute()` and follow any redirects.
2. **Find the declaration.** A global presents above the foreground. For a local route, start at the live caller and walk back through its ancestors. A container and its overlays can use the selected endpoint. If the walk fails, check branch roots, preferring a selected match. Use `branch(...)` to break a tie or reach another branch’s existing flow.
3. **Keep, reuse or insert.** An equal value at the matched declaration can keep the current visit or reveal a previous one. Otherwise, create a visit. A profile shown in a sheet and the same profile pushed by a different declaration are separate visits.

**Automatic crawlback is intentional.** On `A → B → C`, if B declares pushes for C and D, call `await router.present(D())` directly from C. Departure finds B, keeps that visit, removes C and pushes D. The result is `A → B → D`. Do not add a preceding `unwind` to this flow. It would invalidate C’s router. See the [map and example](docs/routing.md#present-a-sibling-by-crawling-back).

## When presentations overlap

One caller resolves a route and its redirects at a time. Only the newest waiting caller keeps its place. Once Departure accepts a request, the matched presenter can finish it even if crawlback removes the original caller. A newer request that is still resolving or gets dropped leaves the accepted insertion alone.

SwiftUI can still be dismissing a view after its visit has left the tree. A branch host can arrive before or after that dismissal. The presenting task waits for both the required teardown and the insertion decision. The new view can appear after `present` returns.

## What survives dismissal

An explicit unwind or native dismissal starts a matching handler on a surviving ancestor before removing the destination. Removing a destination to present another route skips that notification. A reset clears the root path, participating branches and globals. Inactive pushes can survive when their container stays in the tree.

A `GlobalMap` makes sheets and covers available above the foreground flow. A global survives a tab switch or native dismissal underneath it. Its view may need a new host, but its scope and descendants keep their identities. An explicit ancestor unwind or reset can still remove it.

A route redirect replaces the requested route. An [action](docs/actions.md) that asks to reroute can instead run once more at the reached destination.

See [Routing](docs/routing.md), [Branches](docs/branches.md), [Unwinding](docs/unwinding.md) and [Global routes](docs/global-routes.md) for examples and edge cases.

## Where to follow the implementation

| Question | Start here |
| --- | --- |
| Which declarations share a builder? | [RouteDestinationBindings](Sources/Departure/Router/RouteDestinationBindings.swift) collects the catalog. [RouteDefinitions](Sources/Departure/Router/RouteDefinitions.swift) compiles each placement. |
| Which visit owns this destination? | [RouteScope](Sources/Departure/Router/RouteScope.swift) links visits. [RoutePath](Sources/Departure/Router/RoutePath.swift) follows those links from a root or branch. |
| Why did presenting a sibling remove the current screen? | [Presentation lookup](Sources/Departure/Router/RouteTree+PresentationResolution.swift) finds the presenter. [RouteTree](Sources/Departure/Router/RouteTree.swift) plans what to keep. |
| Who finishes a suspended presentation? | [PresentationRequest](Sources/Departure/Router/Router+PresentationRequest.swift) owns the pending insertion. [NavigationOperation](Sources/Departure/Router/NavigationOperation.swift) keeps outgoing views alive through teardown. |

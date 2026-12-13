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

A route type can appear in several places. Each declaration chooses a presentation style there. A shared destination builder turns the route value into a view. Composing a map adds declarations to the receiving scope. An explicit map ID gives that scope a diagnostic label.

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
2. **Find the declaration.** Start from the live caller. A container can use its selected flow. Other branches expose their root declarations. If several branches tie, choose one with `branch(...)`.
3. **Keep, reuse or insert.** An equal value at the matched declaration can keep the current visit or reveal a previous one. Otherwise, create a visit. A profile shown in a sheet and the same profile pushed by a different declaration are separate visits.

**Automatic crawlback is intentional.** On `A → B → C`, if B declares pushes for C and D, call `await router.present(D())` directly from C. Departure finds B, keeps that visit, removes C and pushes D. The result is `A → B → D`. Do not add a preceding `unwind` to this flow. It would invalidate C’s router. See the [map and example](docs/routing.md#present-a-sibling-by-crawling-back).

An accepted request can wait for an outgoing view to leave or a branch host to arrive. Completion does not guarantee that the new view has appeared.

An explicit unwind or native dismissal starts a matching handler on a surviving ancestor before removing the destination. Removing a destination to present another route skips that notification. A reset keeps the app root and can retain inactive history in surviving branches.

A `GlobalMap` makes sheets and covers available above the foreground flow. A global survives a tab switch or native dismissal underneath it. Its view may need a new host, but its scope and descendants keep their identities. An explicit ancestor unwind or reset can still remove it.

See [Routing](docs/routing.md), [Branches](docs/branches.md), [Unwinding](docs/unwinding.md) and [Global routes](docs/global-routes.md) for examples and edge cases.

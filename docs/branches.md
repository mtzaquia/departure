# Branches

`Branches` accepts only `Branch` declarations. Put routes shared by the container beside the group in its enclosing map; declare branch-local routes inside each `Branch`.

A branch owns an independent navigation path. By default, only the selected branch participates. Use `Branches(concurrent: true)` when several branches can participate at once. In both modes, the branches share one sheet or cover at each modal level.

A scope accepts at most one `Branches` group, including through composed `RouteMap` values. Declare `Branch` values inside that group. To compose features, put their maps inside the corresponding `Branch` builders. Multiple groups report a diagnostic and disable that scope's branch container; sibling route declarations remain available.

## Map tabs and connect selection

```swift
enum AppTab: Hashable, Sendable { case home, wallet }

let routes = RootRouteMap {
  Cover(LoginRoute.self)
  Branches {
    Branch(AppTab.home) { Push(HomeDetailRoute.self) }
    Branch(AppTab.wallet) { Sheet(TransactionRoute.self) }
  }
} destinations: {
  LoginFeature.destination
  HomeFeature.detailDestination
  WalletFeature.transactionDestination
}

struct RootView: View {
  @State private var tab: AppTab = .home
  var body: some View {
    TabView(selection: $tab) {
      NavigationStack { HomeView().routing(AppTab.home) }
        .tag(AppTab.home)
      NavigationStack { WalletView().routing(AppTab.wallet) }
        .tag(AppTab.wallet)
    }
    .routing(branch: $tab)
  }
}
```

`WithRouter(routes: routes) { RootView() }` seeds the scope. `.routing(branchValue)` enters its mapped branch and binds presentation. `.routing(branch: binding)` connects the container's presentation and selection to its existing mapped scope; a separate `.routing()` is unnecessary. Without a binding, the first valid branch supplies the initial selection. Duplicate selection values disable the affected branches.

The model owns one selected value. When connected to a view, the container accepts exactly one `.routing(branch:)` binding owner. Multiple owners report a diagnostic, retain the current selection, and disable selection changes until one remains. Removing a binding retains the model's selection and branch history. Once the scope leaves the live tree, outgoing attachments cannot synchronize or restore its bindings. Plain `.routing()` hosts and branch-content `.routing(branchValue)` modifiers do not own the container's selection.

Use branch values representable by the binding's selection type. For example, enum branch values should use a binding to that enum rather than to strings. An incompatible write reports the branch value and both types, rejects activation, and leaves navigation unchanged. Optional bindings can represent their corresponding nonoptional branch values.

Definitions outside `Branch` belong to the enclosing container. Route builders can contain further branch maps, allowing nested containers without a view registration step.

## What survives a tab switch

Each tab keeps its push history. Switching tabs dismisses the outgoing tab’s sheets and covers, including their children. This automatic dismissal skips unwind handlers. A sheet declared on the container belongs to neither tab and stays open.

A [global route](global-routes.md) stays in front and keeps any sheet it needs underneath. Suppose Wallet presents a transaction sheet and a global authentication cover opens above it. If the app selects Home during authentication, the result depends on which tab is selected when the cover finishes dismissing.

- If Home is still selected, Departure closes the transaction sheet and reveals Home. Returning to Wallet shows the screen that opened the sheet.
- If the app has switched back to Wallet, the same transaction sheet is still open.

## Target a branch

```swift
await router.branch(AppTab.wallet).present(TransactionRoute())
```

Obtaining a branch router leaves selection unchanged. Resolution runs first. An accepted branch-local route activates its branch. Rejected requests, missing declarations, and reroutes to common ancestors leave the original target alone.

| Caller | What it can reach |
| --- | --- |
| Container or overlay on the container’s path | The selected branch’s local endpoint and root, then the container’s declarations. |
| A screen in a branch | Its own ancestry first. If that fails, direct branch roots can supply entry points. A selected match wins a tie. |
| `router.branch(id)` | That branch’s existing endpoint and ancestors, including common ancestors. Sibling discovery is disabled. |

In the map above, Home can use `await router.present(TransactionRoute())` because Wallet is the only branch with that entry point. If two other tabs offer the same route and neither is selected, the request stops with a diagnostic. Use the explicit form above to choose Wallet. Reordering those tabs never breaks the tie.

Now suppose the Wallet sheet declares a child Edit screen. Home cannot open Edit through plain discovery, even when Wallet is selected in a split view. Use `router.branch(AppTab.wallet)` to address Wallet's current flow. The transaction sheet must already exist for its child declaration to be available.

If a branch-switching presentation would displace a global, Departure selects the new branch and waits for the global to leave before presenting the requested route. The pending request can still be cancelled or superseded.

Selecting Wallet and showing its content are separate steps. SwiftUI can update the selected tab while Wallet is still outside the window. A single `await router.branch(AppTab.wallet).present(TransactionRoute())` handles both steps.

| While the presentation is pending | What Departure does |
| --- | --- |
| Wallet and the screen presenting the transaction are ready | Inserts the transaction once. |
| SwiftUI is still switching tabs or attaching the presenting screen | Waits. A host refresh during the previous screen’s dismissal cannot cancel the switch. |
| You switch away while waiting for the selected branch’s host, cancel the task, or supersede the request with a newer accepted presentation | Drops the pending request. A late view callback cannot reopen it. |

After two seconds waiting for a host, Departure warns and keeps waiting while the target remains valid. If the presenter disappears from the route tree, its declaration changes or its hosts conflict, Departure discards the pending insertion. It checks the target before removing any more history.

A branch router belongs to its enclosing container, so it survives dismissal of the requesting destination. Removing that container makes it inactive. Chained `branch(...)` calls address mapped nested containers. See the [full lookup order](routing.md#find-the-nearest-eligible-declaration).

## Keep concurrent columns

```swift
let columns = RouteMap {
  Branches(concurrent: true) {
    Branch(NavigationSplitViewColumn.sidebar) { Push(LibrarySettingsRoute.self) }
    Branch(NavigationSplitViewColumn.content) { Push(CollectionRoute.self) }
    Branch(NavigationSplitViewColumn.detail) {
      Replace(MessageRoute.self) {
        Push(AttachmentRoute.self)
      }
      Cover(PreviewRoute.self)
    }
  }
} destinations: {
  LibraryFeature.settingsDestination
  CollectionFeature.destination
  MessageFeature.destinations
  PreviewFeature.destination
}

NavigationSplitView(preferredCompactColumn: $column) {
  NavigationStack { SidebarView().routing(NavigationSplitViewColumn.sidebar) }
} content: {
  NavigationStack { CollectionView().routing(NavigationSplitViewColumn.content) }
} detail: {
  NavigationStack { DetailView().routing(NavigationSplitViewColumn.detail) }
}
.routing(branch: $column)
```

Keep concurrency enabled across size classes. It describes the container, independently of how many columns SwiftUI currently displays. Targeting a column updates the connected compact-column binding and retains the other paths. The app controls visibility, widths, and adaptive layout.

A branch's root replacement changes its selection without a Back entry. A different value clears that slot's descendants; an equal value retains its scope and unwinds descendants. Removing it reveals the original branch content. Other columns retain their paths.

A modal can extend beyond its column. If the list column presents a sheet and the detail column presents a cover, the cover replaces the sheet. Both columns keep their push history. A sheet can present another modal above itself, and any branches inside the sheet share that next level.

The [split-view sample](../SampleApp/SampleApp/Views/SplitBranchesView.swift) exercises targeted pushes, replacement selections, and detail-owned covers.

Next: [Global routes](global-routes.md)

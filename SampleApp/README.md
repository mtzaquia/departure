# Departure Sample App

Run `SampleApp` in `SampleApp.xcodeproj`. The [route map](SampleApp/Routes.swift) declares each screen and its children. The [URL parser](SampleApp/DeepLinks.swift) chooses a starting router. The [app entry point](SampleApp/SampleApp.swift) issues the request.

| Try this | What to watch |
| --- | --- |
| Open Profile while signed out | Profile redirects to Login. The [login flow](SampleApp/Views/LoginView.swift) explicitly resumes the saved route after success. |
| In Settings, tap **Authentication push**, then **Root settings push** | [Authentication](SampleApp/Views/AuthenticationSettingsView.swift) calls `present(LocalDetailRoute())`. Departure [crawls back](../docs/routing.md#present-a-sibling-by-crawling-back) to Settings and pushes Local Detail. Back returns to Settings. |
| Launch with `--scenario=global-routes` | Explore [global presentation](SampleApp/Views/GlobalRoutesProbe.swift) and dismissal in the existing window. |
| Open the split-view lab | [Replace a selection](SampleApp/Views/SplitBranchesView.swift) while retaining the other columns. |

## Push host placement probes

Launch with `--push-host-probe=<scenario>` to exercise navigation host placement through the public API. The controls open sheets, slide and fade covers with their own path-bound stacks, push two levels, unwind, and push again. The first pushed destination deliberately omits `.routing()`.

| Scenario | Shape |
| --- | --- |
| `explicit` | `WithRouter(routes: routes) { NavigationStack { Root().routing() } }` · also opens modal-owned stacks and plain modals. |
| `outer` | `NavigationStack { WithRouter(routes: routes) { Root() } }`, using an automatic host. |
| `missing` | `WithRouter(routes: routes) { NavigationStack { Root() } }` · a push reports the required stack-side `.routing()` placement. |
| `late` | The missing-host shape with an install button that adds `.routing()` inside the stack after a push is pending. |
| `handover` | The outer-stack shape with a removable explicit host · remove it to exercise automatic takeover. |
| `branch` | Two tab branches with their own stacks, `.routing(branchValue)`, and container selection. |

**Read console** queries the whole process log, including `com.apple.SwiftUI` and `eu.lelfe.departure`. The UI tests assert zero misplaced-navigation warnings and attach the captured console for each scenario. A launch option alone selects a fixture; ordinary launches keep the route lab below.

**Push immediate child** requests the next route from the first pushed destination's `.task`, exercising iOS 17's incoming-navigation-transition timing in root and modal-owned stacks.

## Route lab

The sample registers `departure-sample` for the routes in the [catalogue](#deep-link-catalogue). Enter Landing first for the Home and Settings examples.

Open a link in the booted simulator with:

```sh
xcrun simctl openurl booted 'departure-sample://route/message'
```

The sample starts from its active router or `rootRouter.current`. It explicitly targets Home or Settings for branch links, including Settings for `pending-global` and the reroute chain. Other links use the starting router directly. A global declaration is available everywhere, but this sample’s explicit Settings handle still requires Landing.

Departure uses the existing tree. For example, open Dismiss Probe before Nested Modal. A URL cannot construct a missing parent. The [routing guide](../docs/routing.md#find-the-nearest-eligible-declaration) explains which declaration wins.

Routes conforming to `SampleDeepLinkRoute` also provide a failable initializer.

```swift
let url = URL(string: "departure-sample://route/message")!
let route = MessageRoute(url: url)
```

## Deep-link catalogue

| Route | URL | Declaration context / result |
| --- | --- | --- |
| `LandingRoute` | `departure-sample://route/landing` | Start · cover |
| `StartInfoRoute` | `departure-sample://route/start-info` | Start · sheet with compact cover adaptation |
| `LoginRoute` | `departure-sample://route/login` | Router root · global cover |
| `LoginReplacementRoute` | `departure-sample://route/login-replacement` | Router root · global cover above the current flow |
| `LoginDetailRoute` | `departure-sample://route/login-detail` | Login · push |
| `LoginNoticeRoute` | `departure-sample://route/login-notice` | Login · local sheet in the global flow |
| `ProfileRoute` | `departure-sample://route/profile` | Home branch · sheet, redirects to Login when signed out |
| `AuthenticationSettingsRoute` | `departure-sample://route/authentication-settings` | Settings branch or Appearance Settings · push |
| `LocalDetailRoute` | `departure-sample://route/local-detail` | Settings branch · push |
| `TopLevelSheetRoute` | `departure-sample://route/top-level-sheet` | Authentication Settings when reached from that flow, otherwise Landing |
| `TopLevelCoverRoute` | `departure-sample://route/top-level-cover` | Landing · cover |
| `TopLevelReplacementCoverRoute` | `departure-sample://route/top-level-replacement-cover` | Landing · ordinary cover |
| `GlobalPassthroughSheetRoute` | `departure-sample://route/global-passthrough-sheet` | Router root · global sheet with background interaction |
| `GlobalScrimSheetRoute` | `departure-sample://route/global-scrim-sheet` | Router root · blocking global sheet |
| `PendingGlobalRoute` | `departure-sample://route/pending-global` | Router root · global cover requested through Settings |
| `NavigationBarFadeOcclusionRoute` | `departure-sample://route/navigation-bar-fade-occlusion` | Home branch · fade cover |
| `LifecycleTeardownRoute` | `departure-sample://route/lifecycle-teardown` | Home branch · push with a `ScrollView` lifecycle probe |
| `AppearanceSettingsRoute` | `departure-sample://route/appearance-settings` | Settings branch · push |
| `AlertRoute` | `departure-sample://route/alert` | Router root · global fade cover |
| `PasscodeRoute` | `departure-sample://route/passcode` | Router root · fade cover whose gestures are controlled by the sample |
| `PasscodeOverlayRoute` | `departure-sample://route/passcode-overlay` | Router root · global fade cover |
| `MessageRoute` | `departure-sample://route/message` | Home branch · fade cover |
| `DismissProbeRoute` | `departure-sample://route/dismiss-probe` | Home branch · sheet |
| `NestedModalRoute` | `departure-sample://route/nested-modal` | Dismiss Probe · nested sheet |
| `SettingsModalRoute` | `departure-sample://route/settings-modal` | Settings branch · sheet |
| `RerouteChainStartRoute` | `departure-sample://route/reroute-chain-start` | Resolves through Intermediate to Final |
| `RerouteChainIntermediateRoute` | `departure-sample://route/reroute-chain-intermediate` | Resolves to Final |
| `RerouteChainFinalRoute` | `departure-sample://route/reroute-chain-final` | Settings branch · sheet |
| `DroppedRoute` | `departure-sample://route/dropped` | Deliberately drops during route resolution |
| `UndeclaredRoute` | `departure-sample://route/undeclared` | Deliberately has no declaration and no-ops |

## Query parameters

- `departure-sample://route/login?next=profile` sets `LoginRoute.nextRoute`. `next` accepts any catalogue path.
- `departure-sample://route/authentication-settings?local-route=true` starts with the route-controls rebuild toggle enabled; definitions remain fixed. Accepted values are `true`, `false`, `1`, and `0`.
- `departure-sample://route/appearance-settings?value=01234567-89AB-CDEF-0123-456789ABCDEF` supplies the route's optional UUID value.

Invalid schemes, hosts, paths, UUIDs, and Boolean parameter values are ignored.

## Routed scroll lifecycle regression

Open **Lifecycle teardown** from the Home branch. The fixture replaces a visible `ScrollView`
that binds predefined branches, forcing its lifecycle representable to dismantle while
`routePhase` is observed. Repeatedly tap **Replace routed scroll**, then send the simulator Home and
bring Departure back to the foreground between replacements. The generation must advance, the
nested route phase must return to `active`, the background-transition counter must advance, and
the app must remain running without a Swift exclusivity trap.

## Concurrent split-view branches

Choose **Split-view lab** on the start screen. The three-column layout uses ordinary
`NavigationSplitView` and `NavigationStack` views with `Branches(concurrent: true)` in its
route map. The view connects selection with `.routing(branch: $column)`. **Show content** and **Show detail** address a sibling explicitly through
`router.branch(...)`. On compact layouts the preferred compact column reveals the target;
on iPad the other columns retain their paths. **Cover from detail** demonstrates the
existing full-screen cover behavior and captured `unwindRoute` dismissal.

**Select detail** uses `Replace` to select an in-place detail root. **Select next** changes
the root without adding a Back entry. **Open child** demonstrates ordinary nested pushes;
**Replace from child** clears that navigation, and **Clear selection** restores the original
branch content. Other columns keep their paths throughout.

The main route lab also uses scoped environment routers. Cross-branch actions demonstrate
both automatic container discovery and explicit targeting, and the external URL coordinator retains live environment contexts
rather than relying on a globally current routing scope.

The start screen's **About this sample** sheet binds a domain-only route using
`RouteDestination`. It displays the live `routePresentation` environment value and
dismisses using the supplied scoped unwind action. Its single
`Sheet(StartInfoRoute.self, compactAdaptation: .cover)`
declaration remains a sheet on regular iPad layouts and slides up as a full-screen cover
in compact layouts. The declaration and child tree remain fixed; the displayed metadata
reports the effective style, whether the destination is within a sheet, and global-route
membership. Other sheets use
the default `.none`. All flows use type-only map declarations and typed builders in
`destinations:` closures. Shared entries use a root-only `GlobalMap`; destination implementations and app state own dismissal rules.

## Global routes and consumer-owned dismissal

Choose **Global routes and passcode** on the start screen, or launch directly with `--scenario=global-routes`. The lab declares 2FA, a fade passcode cover, and a confirmation sheet once in a global map. Root and detail views can request them without duplicate declarations.

| Promise | Interaction | Visible evidence | Proof |
| --- | --- | --- | --- |
| Shared declarations | Present 2FA from root and detail | Return to the invoking screen and retained input | Package and UI tests |
| Existing window and inherited configuration | Open fade Passcode or 2FA | `Same window: true` and inherited configuration | Native UI test |
| Ordinary covered-source navigation | Request app detail from the covered root | Passcode leaves and app detail appears | Package and UI tests |
| Child and global presentations | Present 2FA, declared Help, or a pushed child | A new destination takes over; Done can return to the same Passcode instance | Package and UI tests |
| Ancestor navigation | Crawl back to app detail from an overlay | Ordinary crawlback removes the global flow | Package and UI tests |
| Consumer-owned gesture policy | Open the confirmation sheet | The sample disables swipe dismissal; Done dismisses it | Native verification |

The sample's destination builders apply `.interactiveDismissDisabled()` to Passcode and the confirmation sheet. This does not restrict router commands. Consumers decide which presentation, unwind, reset, and action requests their app sends; Departure adds no dismissal policy. Unlock uses the ordinary captured unwind action. Toolbars and presentation appearance use native automatic behavior without device-specific overrides or preference forwarding.

## Presentation replacement regressions

Launch with `--sheet-focus-probe` for a branch-owned sheet, add `--sheet-focus-root`
for a root-owned sheet, or add `--sheet-focus-pushed` for a pushed screen owning the sheet.
Add `--sheet-focus-fade` to the root probe to exercise the same lifecycle with a fading cover.
**Present then replace** sends two sequential public routing requests before the first
sheet appears. The update variant yields once between requests. Both must display **Sheet 2**
and allow it to unwind normally. `SheetFocusTests` covers these cases alongside native
focus retention, swipe dismissal, replacement of a visible sheet, and repeated reopening.

Add `--sheet-focus-global` to exercise a globally declared sheet in the existing window.
Combine it with `--sheet-focus-slide` or `--sheet-focus-fade` for global covers.
Swipe the sheet down, reopen it, replace it, and use **Unwind sheet** to clear the route
programmatically. The global `SheetFocusTests` repeat these interactions with Debug
exclusivity checking enabled; dismissal must leave the underlying hierarchy usable and
allow the next presentation to appear.

The **Split-view lab** covers replacing selected content from a pushed child. Select a detail
root, open its child, and choose **Replace from child**. The child must pop before the next
selection appears, without adding a Back entry or clearing another column's navigation.

## Read an ancestor unwind action

Open Profile while signed out, choose the login flow's detail push, then tap **Dismiss login flow**. The detail uses `@UnwindRoute(.nearestModal)` to dismiss its enclosing modal route and descendants without receiving an action through an initializer or custom environment key. Other dismissal buttons use the local `@UnwindRoute` reader. The focused UI test is `testAncestorUnwindReaderDismissesLoginFlowFromPushedDetail`.

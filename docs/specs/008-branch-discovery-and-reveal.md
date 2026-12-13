# Branch discovery and reveal

## Accepted behavior

A plain presentation can reveal the branch that owns the requested route. An explicit `router.branch(...)` chooses a starting flow. Neither operation changes selection until the resolved route has a valid target.

[Route discovery](../../Sources/Departure/Router/RouteTree+PresentationResolution.swift) uses the source that is live after asynchronous resolution. [Global routes](011-global-routes.md) use the root catalog. Local requests follow these rules.

1. Walk the caller's ancestry, nearest first. When visiting a container on the caller's own path, check its selected branch's current destination and branch root before the container. This lets a container or an overlay on its path address the selected flow.
2. If the ancestry has no match, check direct branch roots at each enclosing container, nearest first. Prefer a selected match. Otherwise, a single matching branch wins. Multiple matching branches at the same container stop lookup with a diagnostic. Reordering those branches has no effect on the result.
3. An explicit branch handle starts at the chosen branch's current local endpoint and searches its ancestry only. It skips both automatic steps into other branches. Chained handles can reach nested branch containers.
4. A conflicting declaration stops lookup wherever it is encountered. Rejection, including ambiguity, leaves the current selection and history intact.

An endpoint reached through another branch's push history stays private to that flow. A global begins a separate foreground flow. A branch handle stops at the last local scope before the global, including when following a chain of branch IDs.

| Request | Result |
| --- | --- |
| Home requests a type declared only at Wallet's root | Select Wallet, even before its view mounts. |
| Home requests a type declared at both Wallet's and Settings' roots | Stay on Home. Choose a target with `branch(...)`. |
| A container and its selected branch both declare the requested type | A request from that container uses the selected branch. |
| A container and an unselected branch both declare the requested type | The container wins. |
| List requests a child of a screen pushed in the selected Detail column | The child is unavailable from List. Address Detail explicitly. |
| A caller below a global requests a child of that global | The child is available through the global's own router. |

[Presentation planning](003-route-addressing.md#equality-and-existing-presentations) applies equality to the winning declaration. [Execution](../../Sources/Departure/Router/Router+RouteDeclaration.swift) activates the required branches and coordinates host readiness. The presentation owner and enclosing container can differ. This allows a push in a branch to remove a covering modal without discarding unrelated history.

Regression coverage lives in [RouteDiscoveryTests](../../Tests/DepartureTests/RouteDiscoveryTests.swift), [ScopedRouterTests](../../Tests/DepartureTests/ScopedRouterTests.swift) and [NestedBranchLookupTests](../../Tests/DepartureTests/NestedBranchLookupTests.swift).

## Open questions

- Should automatic discovery also descend through nested branch roots without an explicit chain? Today it checks direct branch roots only.
- Can a nested binding reject a selection after an outer branch has changed? Establish a public reproduction before changing activation.

## Historical behavior on 2026-10-08

One ordered resolver reads each candidate's immutable definitions and constructs the resolved target once. The separate ancestry lookup and branch attachment helpers, including the helper that rebuilt an existing match, are removed. Selected-destination look-forward, selected-root precedence, container precedence, declaration-order sibling fallback, explicit branch boundaries, and conflict stopping retain their existing order. Root-owned elevated entries use the same definition resolver with selected-destination look-forward disabled; they remain a separate fallback across space boundaries.

The target retains both its presentation anchor and enclosing declaration/container anchor. A push declared at a branch root can discard that branch's current detail; a push declared on that detail retains it. In both cases discovery through an enclosing modal can remove the enclosing modal without discarding unrelated branch history. The target's branch association derives from its presentation anchor's ancestry relative to its container anchor, rather than storing another branch ID. Enclosing selections still validate together, while the final branch activation and host wait remain at their existing staging boundary.

The resolver adds no persistent state, registry, route-address API, or scope. Equality, unwind plans, outgoing snapshots, source authority, and native readiness still operate after discovery. This pass removes **30 net production Swift lines**. Tests that inspected the removed helpers now inspect compiled definitions or the canonical resolver; no test-only lookup wrapper is retained.

Public-routing regressions verify both push anchors behind an enclosing modal and a selected destination inside nested branches. The latter retains its exact detail while resolving its outer container and branch correctly. These scenarios use `RootRouter`, `WithRouter`, and public presentation requests without synthesizing destination paths.

Validation: **255 package tests in 15 affected suites passed**, and the optimized Release build passed. Evidence: `/tmp/departure-ordered-resolver-focused-final.log` and `/tmp/departure-ordered-resolver-release.log`.

All **five mounted macOS tests** passed, including both elevated fade priorities. Four unchanged iOS 27 UI cases passed for ancestor push replacement, automatic branch crawl and stack persistence, tab-host replacement, and split-column targeting/local dismissal. Both unchanged iOS 17.5 cases passed for automatic branch crawl and native Back/re-push. These are focused checks; the complete UI suite was not repeated after the preceding beta checkpoint. No resolver or UI-test source changed during the final native checks.

Evidence: `/tmp/departure-ordered-resolver-mounted-macos.log`, `/tmp/departure-ordered-resolver-native-27.log`, and `/tmp/departure-ordered-resolver-native-17.log`. XcodeBuildMCP bundles are `test_sim_2026-10-08T20-12-30-902Z_pid99910_f8046b9c.xcresult` (iOS 27) and `test_sim_2026-10-08T20-17-18-822Z_pid3694_0f20af2c.xcresult` (iOS 17.5).

# Departure design records

For current behavior, start with [the navigation model](../../CONTEXT.md) and [the usage guides](../../README.md#documentation). These records explain decisions at different revisions. Priority spaces, detached windows and dismissal protection have been retired.

| Record | How to read it |
| --- | --- |
| [001 · Route maps and view bindings](001-route-map-declarations.md) | Original map design. See [routing](../routing.md) for current composition rules. |
| [002 · Route destinations and context](002-route-destinations.md) | Original destination design. See [destination context](../routing.md#use-destination-context). |
| [003 · Route lookup and navigation semantics](003-route-addressing.md) | Historical lookup rules. Use [current lookup](../routing.md#find-the-nearest-eligible-declaration). |
| [004 · Implementation architecture and simplification](004-implementation.md) | Historical architecture and validation of the map rewrite. |
| [005 · Independent priority spaces](005-independent-priority-spaces.md) | Superseded by [global routes](../global-routes.md). |
| [006 · Navigation operations](006-navigation-operations.md) | Start with the current implementation section for request and teardown ownership. |
| [007 · Behavioral audit](007-behavioral-audit.md) | Historical audit, including proposals and retired features. |
| [008 · Branch discovery and reveal](008-branch-discovery-and-reveal.md) | Branch lookup decisions and validation. See [targeting](../branches.md#target-a-branch). |
| [009 · View lifecycle and model reconciliation](009-view-lifecycle-reconciliation.md) | Start with the current implementation section for scope and view lifetimes. |
| [010 · Push host placement](010-push-host-placement.md) | SwiftUI reproduction and host placement checks. See [stack setup](../routing.md#connect-pushes-to-a-navigation-stack). |
| [011 · Global maps](011-global-routes.md) | Global presentation design. See [current dismissal behavior](../unwinding.md#what-happens-when-a-route-leaves). |

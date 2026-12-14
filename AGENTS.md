# AGENTS.md

- If using XcodeBuildMCP, use the installed XcodeBuildMCP skill before calling XcodeBuildMCP tools.
- Do not mention agents or agent tooling in commit messages, pull request titles, or pull request descriptions.
- Merge pull requests with squash merge; merge commits are not allowed for this repository.
- When drafting release notes, compare the target release against the previous tag and write in a user-facing style:
  - Group entries under `Added`, `Changed`, and `Fixed` based on user-visible behavior, not implementation mechanics.
  - Avoid internal-only details such as helper conformances, ordering used only by router internals, file renames, or test/sample-only changes unless they affect public usage.
  - Merge closely related API-surface changes into one entry instead of listing every type separately.
  - Be precise about API names and deprecation status; do not call an API deprecated unless that exact overload or symbol is deprecated.
  - Classify behavior corrections as fixes, even when they were implemented by adding infrastructure.

## Navigation changes

- Start with [the navigation model](CONTEXT.md) and [the guide index](llms.txt). The [design records](docs/specs/README.md) include historical behavior.
- Preserve automatic crawlback. When B declares pushes for C and D, presenting D from C in `A → B → C` should produce `A → B → D` in one call. Keep route resolution async and preserve diagnostic output.
- Run `swift test --no-parallel` for engine changes. For SwiftUI presentation changes, also run the affected `SampleAppUITests` in `SampleApp/SampleApp.xcodeproj` on iOS 17 and a recent iOS simulator. Report the versions and any checks you could not run.

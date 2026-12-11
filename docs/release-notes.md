# Unreleased

## Fixed

- Global sheets and covers stay active across exclusive branch switches and native dismissals beneath them. Their captured unwinds still deliver results and reveal the surviving destination or newly selected branch.
- Departure warns in Release builds when a captured `.current` unwind drops a payload because its source has left navigation.

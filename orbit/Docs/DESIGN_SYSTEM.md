# Orbit design system

Native SwiftUI, Apple system fonts and a monochrome look. Colors, motion, haptics and press styles live in `Orbit/Core/OrbitCore.swift`; shared pieces such as rows, groups and heroes live in `Orbit/Views/OrbitComponents.swift`. Use them instead of adding local visual scales.

- Canvas and fills: `orbitBackground`, `orbitSurface`, `orbitBadge`. Surfaces are flat. Depth comes from fill, not shadows; only the floating error toast has one.
- Text: `.primary`, and `orbitSecondary` for supporting text on a fill.
- Actions: at most one black main action per screen (`OrbitPrimaryButtonStyle`); everything else is gray (`OrbitSecondaryButtonStyle`). Buttons are 56 points high, 48 inside a group.
- Shape says what a thing does: a capsule or a row in an `OrbitGroup` can be tapped; plain text beside a small round badge (`OrbitFact`) cannot.
- Status: `orbitConnected` only for a TV that answers, `orbitError` for problems and forgetting a TV, `orbitPower` only for the power key.
- Motion: `OrbitMotion` only. A press shows at once and eases on release; things that appear or change fade. Reduce Motion removes the press scale.
- Haptics: views report what happened through `Haptics.shared.play(_:)`. Controls report presses, the model reports failed commands, so one touch never buzzes twice.
- Spacing: `OrbitLayout` only, never a local number for where a screen starts. Sides are 24 points. A screen with an icon and title starts at `heroTop` below the bar, in every state, so nothing moves when it changes; a screen of rows starts at `listTop`. Groups without a title are `groupGap` apart. Facts under a title go in an `OrbitFactList`. Welcome and the paywall share their spare room above and below instead.
- Large text: at accessibility sizes screens scroll, footers join the content and side-by-side keys stack. Touch targets are at least 44 points.

Before merging, inspect onboarding, no-TV home, Find TV, remote, Your TVs, TV Details, settings, pairing and paywall in light and dark appearance, on a small iPhone, at large text sizes and with Reduce Motion.

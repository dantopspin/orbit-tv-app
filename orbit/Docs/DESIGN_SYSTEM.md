# Orbit design system

Orbit keeps its native SwiftUI layout and monochrome identity. The shared tokens and button styles live in `Orbit/Core/OrbitCore.swift`; use them when adding screens rather than introducing local visual scales.

- Canvas and surfaces: `orbitBackground`, `orbitSurface`, `orbitSubtleSurface`, `orbitSurfaceRaised`, `orbitSeparator`.
- Primary actions: `orbitAccent` and `orbitOnAccent`; system foreground and background adapt to appearance.
- Power: `orbitPower` / `orbitOnPower`. Green communicates success/connection and orange warning. Native destructive actions retain system semantics; the existing purchase celebration retains its confetti.
- Elevation: `orbitShadow` roles (control, panel, raised/subtle panel, floating, hero, power, selected/unselected). Choose by purpose, not screen.
- Buttons: `OrbitPressStyle` and `OrbitPrimaryButtonStyle` share timing, disabled feedback and Reduce Motion handling. Native navigation, list, sheet and destructive controls remain native. Geometry-specific button radius and CTA heights remain configurable.
- Use native text styles and the common 44-point minimum target where space allows. Keep the remote's physical control geometry and paywall's existing layout.

Before merging, inspect onboarding, no-TV home, discovery/manual IP, remote controls, settings, pairing and paywall in light and dark appearance, smaller iPhones, Dynamic Type and Reduce Motion. No visual simulator verification has been completed in the Linux editing environment.

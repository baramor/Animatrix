# Animatrix

A native 2D animation studio for iPad (iPadOS 17 or later), written in Swift, SwiftUI and Metal.

## What works in this version (0.3)

This covers phases 1 to 3 of the plan, phase 4 apart from the items listed below, and the camera from phase 6. Everything on screen is meant to do something; there are no placeholder buttons.

- **Drawing:** ten brushes and an eraser with pressure, tilt, grain, wet edges, scatter and stabilization; editable and duplicable brushes; fill, eyedropper, line, rectangle, ellipse; lasso with move, scale, rotate and flip; symmetry and grid.
- **Layers:** opacity, 12 blend modes, clipping, alpha lock, locking, color labels.
- **Timeline:** holds, drag to move or stretch, add, duplicate, copy and paste, split, retime on ones to fours, linked repeating cycles, playback range, speed, loop, skipped-frame count.
- **Vector layers:** pressure-sensitive strokes that stay editable, a pen tool, point and handle editing, solid and gradient fills, variable line width, morphs between drawings with easing, conversion to painted layers, and SVG export.
- **Motion:** keyframes for position, size, rotation and opacity on every layer; easing presets including bounce, elastic, anticipate and overshoot; an editable timing curve; a graph editor; curved motion paths shown on the canvas; a movable pivot. You can keep drawing on a layer while it moves.
- **Camera:** pan, zoom, turn and handheld shake over a canvas larger than the finished picture.
- **Onion skin:** separate counts, tints and on/off for previous and next drawings.
- **Projects:** gallery, autosave, a backup manifest for interrupted saves, undo limited by memory.
- **Export:** MP4, MOV with transparency, GIF, animated PNG, PNG sequence, single PNG.

## Not built yet

Tracing painted art into vectors, automatic in-betweens for painted drawings, motion blur, multiple cameras, scene transitions, rigging, audio and lip-sync, effects, AI tools, storyboards, multiple scenes, layer masks, smudge and blur, perspective guides, custom brush tip images, JPEG export, version history.

## Layout

| Folder | Contents |
| --- | --- |
| `Core` | Timeline, brush strokes, undo, tiles, file format, flood fill. Plain Swift, no Apple frameworks. |
| `CoreTests` | Tests for `Core`. Run with `swift test`. |
| `App/Engine` | Metal renderer, shaders, export. |
| `App/Model` | One open project and every action on it. |
| `App/UI` | Canvas input and the SwiftUI interface. |

## Build

On a Mac: `brew install xcodegen && xcodegen generate`, then open `Animatrix.xcodeproj`.

Without a Mac: push to `main` in a public GitHub repository. The included workflow runs the tests, builds the app and uploads `Animatrix-ipa` and simulator screenshots. Install the `.ipa` from Windows with Sideloadly.

## Touch and keys

Two fingers move, zoom and turn the canvas. Two-finger tap undoes, three-finger tap redoes. Pencil double-tap switches to the eraser.

Space plays, left and right step frames, up and down jump between drawings, N adds a drawing, D duplicates, minus and equals change the hold, K adds or deletes a key. B, E, G, I, S, V, L, R and O pick tools, plus P and A on vector layers.

# Animatrix

A native 2D animation studio for iPad (iPadOS 17 or later), written in Swift, SwiftUI and Metal.

## What works in this version (1.5)

This covers phases 1 to 3 of the plan, phase 4 apart from the items listed below, phases 5 and 7, and phase 6. Everything on screen is meant to do something; there are no placeholder buttons.

- **Drawing:** fifteen brushes, including smudge and blur, and an eraser with pressure, tilt, grain, wet edges, scatter and stabilization; editable and duplicable brushes; fill, eyedropper, line, rectangle, ellipse; lasso with move, scale, rotate and flip; symmetry, grid, and one, two and three point perspective guides that strokes can follow; QuickShape, which turns a held stroke into a clean line, arc, circle, triangle or rectangle; shapes whose points can be moved after drawing; copy, cut and paste between drawings, films and other apps; brush tips from photos, files or drawings.
- **Layers:** opacity, 12 blend modes, clipping, masks, alpha lock, locking, color labels.
- **Groups:** layers gathered into a group move, fade, blend and take effects as one picture, with movement keys of their own; one skeleton can bend every layer in the group, with the choice of which layers and which bones.
- **Timeline:** holds, drag to move or stretch, add, duplicate, copy and paste, split, retime on ones to fours, linked repeating cycles, playback range, speed, loop, skipped-frame count.
- **Selecting drawings:** tap or swipe to pick several, on any number of layers, then drag them all while the others make room, or repeat, duplicate, copy, retime, reverse or delete them together.
- **Vector layers:** pressure-sensitive strokes that stay editable, a pen tool, point and handle editing, solid and gradient fills, variable line width, morphs between drawings with easing, conversion to painted layers, and SVG export.
- **Rigging:** bones in painted or vector drawings, limbs that bend when a hand or foot is dragged, planted feet, turn limits, linked bones, automatic weights with hand painting, several layers on one rig, a person skeleton, ready-made movements, saved poses, and rigs that can be reused in other films.
- **Sound:** import and voice recording, waveform tracks, trimming, splitting, fades and volume, scrubbing by ear, playback locked to the picture at every speed, and sound in MP4 and MOV exports.
- **Lip-sync:** mouth shapes suggested from the sound alone or from typed dialogue, a starter mouth for each shape that can be redrawn once and changes everywhere, and hand editing on the timeline.
- **Motion:** keyframes for position, size, rotation and opacity on every layer; easing presets including bounce, elastic, anticipate and overshoot; an editable timing curve; a graph editor; curved motion paths shown on the canvas; a movable pivot. You can keep drawing on a layer while it moves.
- **Cameras:** pan, zoom, turn and handheld shake over a canvas larger than the finished picture, and any number of cameras with cuts and glides between them.
- **Carry Forward:** details drawn on one drawing follow it through the others, squashing, stretching, turning, rolling or bending with it, on a layer of their own; fix one by hand and carry on from there.
- **Draw over video:** a clip from Photos or Files becomes a guide layer, frame by frame, left out of the finished film. Any layer can be a guide.
- **Film colors:** named colors that can be changed in every drawing of a scene or the whole film at once.
- **Coloring:** fill one drawing, the later ones or all of them with one tap; gaps in sketchy lines are closed; colors go on their own layer under the lines and keep their timing and motion.
- **Text:** words on their own layer in any font, with size, spacing, outline, gradient, scaling and turning, editable later or turned into shapes.
- **Simplify points:** thins out the points of shapes at any time, for picked shapes, a drawing or a whole layer, with a live preview.
- **Timeline edges:** drag either end of a drawing. A quick drag takes its neighbors along; resting first leaves them where they are.
- **Backups:** whole films, or everything, in one file that can be kept in iCloud Drive and restored on any iPad.
- **In-betweens:** draws the frames between two painted drawings by matching and bending their parts, as ordinary drawings you can touch up.
- **Tracing:** turns painted drawings into editable vector shapes, with a live preview.
- **Library:** saves drawings, layers and rigged characters for use in any film; pictures and photos can be added as layers.
- **Scenes and storyboard:** films of many scenes with notes, planned lengths, dissolves, fades, wipes and pushes, music under the whole film, full playback, one-file export and a printable PDF.
- **Effects:** 18 stackable effects for layers and the whole picture, including blur, motion blur that follows movement, glow, bloom, shadows, outlines, color correction, levels, curves, gradient maps, grain, distortion and color removal. All are non-destructive and can be animated, copied and saved as looks.
- **Onion skin:** separate counts, tints and on/off for previous and next drawings.
- **Projects:** gallery, autosave, a backup manifest for interrupted saves, undo limited by memory, and a version history with automatic and named versions.
- **Export:** MP4, MOV with transparency, GIF, animated PNG, PNG sequence, single PNG or JPEG.

## Not built yet

AI tools.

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

Space plays, left and right step frames, up and down jump between drawings, N adds a drawing, D duplicates, minus and equals change the hold, K adds or deletes a key. B, E, G, I, S, V, L, R and O pick tools, plus P and A on vector layers and J, H and W on rigged ones.

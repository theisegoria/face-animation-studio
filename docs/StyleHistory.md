# Standalone face style history

A `.facestyle` carries expression controls, viseme weights, language and optional behaviour settings. It can be reused on another line. The consuming `.faceproject` keeps its own dialogue, audio, phoneme timing, gaze targets and reaction cues. An edit on a standalone style never rewrites that project.

## Edit, close and resume

Build the current CLI from the repository root. Each `style-edit` invocation writes to a fresh destination. The following example creates a style from the editor defaults. You can also begin with a file made by **Save Style**.

```sh
swift build -c release -j 2 --product face-animation
cli=.build/release/face-animation
mkdir -p build
work=$(mktemp -d "$PWD/build/styles.XXXXXXXX")
"$cli" style-edit new --out "$work/Base.facestyle"
"$cli" style-edit "$work/Base.facestyle" language ja --out "$work/Japanese.facestyle"
"$cli" style-edit "$work/Japanese.facestyle" pose aa jawOpen 0.45 --out "$work/Open.facestyle"
"$cli" style-edit "$work/Open.facestyle" gaze dwell 0.9 --out "$work/Look.facestyle"
"$cli" style-edit "$work/Look.facestyle" reaction startle decay 0.4 --out "$work/Current.facestyle"
"$cli" history list "$work/Current.facestyle"
"$cli" history undo "$work/Current.facestyle"
"$cli" history redo "$work/Current.facestyle"
"$cli" history verify "$work/Current.facestyle"
"$cli" style-edit "$work/Current.facestyle" plain --out "$work/Share.facestyle"
```

The first changed edit starts history automatically. Undo and redo update the selected file in place. An unchanged edit keeps the current cursor. Editing after an undo creates a new continuation and discards redo steps in the new output. The input file remains available. Use `history extract FILE --original --out COPY.facestyle` for the original bytes.

Pass the resulting style to `bake` or `stream` with `--style`. Both read the active settings. The example below bakes a silent test line with no audio input.

```sh
"$cli" bake Examples/Silent.json --style "$work/Share.facestyle" --out "$work/Silent.facetrack"
```

## Individual edits

Use one edit per command, between the input name and `--out`. Tokens and channel names are case-sensitive.

| Edit | Effect |
| --- | --- |
| `language en` or `language ja` | Choose the language label. |
| `expression surprise` | Select a named expression from `face-animation --help`. |
| `control blink 24` | Edit one control. Keys are `emotion`, `intensity`, `jaw`, `lip`, `blink`, `gaze`, `head` and `seed`. |
| `pose aa jawOpen 0.45` | Set one viseme channel to a weight from 0 to 1. Use `default` instead of the weight to remove the override. Lip closure constraints still apply. |
| `gaze dwell 0.9` | Edit a [gaze controller](Gaze.md) setting. Other keys are `pursuit`, `catchUp`, `headThreshold`, `eyeLimit`, `glanceProbability`, `salienceWeight`, `baseDuration` and `peakSpeed`. |
| `reaction startle decay 0.4` | Edit a [reaction](Reactions.md). Keys are `onset`, `hold`, `decay`, `headDip`, `blinkRate` and `saccadeRate`. |
| `reaction-pose startle browInnerUp 0.55` | Change one channel in that reaction while retaining its other settings. |
| `lexicon happy intensifiers very really` | Replace the selected [lexicon](EmotionArcs.md) list. Use `softeners` for the other list. |
| `reset gaze`, `reset reaction startle`, `reset lexicon happy` | Remove the specified customisation. |

## Compatibility and sharing

The active settings remain at the top level of the JSON. Version 1 supports the original language, controls and pose tables. Gaze or reaction settings require version 2. Lexicons require version 3. Removing those settings or undoing their edits restores the lowest supported version. A reader that supports the active style version can ignore the additional `suite` history field. Earlier readers may reject newer style versions.

History includes previous settings, custom words and any linked references. To share only the current settings use the `plain` edit. A plain file opens without an undo chain, but retains the version needed by its active features. Saving a style from a project creates an independent snapshot.

## Swift and verification

Use `FaceStyleHistory(data:)` to open a style or `FaceStyleHistory(style:)` to begin with a validated value. Apply a `FaceStyleEdit`, call `undo()` or `redo()`, then use `encoded()` to retain history. Use `editor.style.encoded()` for a plain copy. `FaceStyle.read(_:)` returns the active style. Invalid edits leave the style and cursor unchanged.

Run `STUDIO_HISTORY_LONG=1 swift test -j 2 --filter styleHistoryReplayStandalone` for 1,000 seeded sequences of 50 edits. It checks all intermediate bytes through undo and redo, reopening the file at both endpoints. This exercises the standalone style separately from the project history test.

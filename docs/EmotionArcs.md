# Sentence intensity

**Opt in** with **Sentence intensity → Edit Text** in the inspector. Open the sample, choose Happy, set the language to English, click **Try Demo** and apply. Click a range to seek to its midpoint. The multiplier changes the strength of the selected expression. The speech provider or editor still chooses the label. Analysis never posts a reaction, synthesises speech or changes phoneme timing.

Each spoken group needs one sentence. Newlines separate sentences explicitly. NaturalLanguage also splits sentences within a line. The analyser groups the supplied phonemes by `sil`, `sp`, `pause` or gaps of at least 100 ms. A missing text or an unequal sentence and group count gives a flat line with a reason. The inspector reports an unavailable language or score for each aligned sentence when applicable. Gaps use a smooth transition centred on the pause, up to 200 ms wide.

## Command line

Use a UTF-8 text file of up to 64 KiB and 256 sentences. [Arc.txt](../Examples/Arc.txt) provides two example sentences for the silent [closure fixture](../Examples/Closures.speech-info.json). Its purpose is to exercise the two timed groups and mouth constraints. It is not a transcript.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build
"$cli" bake Examples/Closures.speech-info.json --emotion happy --arc-text Examples/Arc.txt --arc-language en --out build/Arc.facetrack
"$cli" inspect build/Arc.facetrack
"$cli" convert build/Arc.facetrack --out build/Arc.json
```

Omit `--arc-text` to retain the previous output. The language comes from `--arc-language en|ja`, the selected style or English by default. The streaming API ignores arcs because future pauses and sentences are needed for alignment.

## Local analysis and privacy

The app queries the installed NaturalLanguage schemes. If sentence tagging is unavailable, it can submit one isolated sentence as a paragraph. It requests no asset download. Supported sentiment scores contribute up to ±0.20 to the multiplier. Positive scores strengthen happy, negative scores strengthen the negative expressions and magnitude drives the remaining labels. Neutral still has no expression pose. Intensifiers add 0.25 and softeners subtract 0.25, with softeners taking precedence. Lexicon matching uses case-insensitive whole words. With the language set to Japanese, an entry must equal one word token or a run of consecutive tokens from the installed word tokenizer, and the default lists are とても, 本当に, すごく and 非常に against ない, あまり, 全然 and 少し. The default lists and their replacements are editable per emotion. Use comma-separated individual words, up to 128 total per label.

Projects with text or custom lexicons use version 3. Disabling the arc retains text for later editing. **Remove Text** erases it from the current project, as does importing another timing file. A style with a custom lexicon uses version 3 and stores only the word lists alongside its normal control settings. The line text stays out of styles, tracks, glTF and CSV. Review editable projects and custom lexicons before sharing.

## Binary metadata

With the arc enabled, FTRK v3 preserves the existing 32-byte header, 61-float frames and v2 gaze and reaction words. The extension at byte 32 contains the gaze flag, reaction bit mask and sentence count N as little-endian UInt32. Its total size in the header is 12 + 16N bytes. The next N records hold start and end in microseconds, a Float32 multiplier and a UInt32 source code. Source codes in order from zero are `sentiment`, `sentimentAndLexicon`, `missingText`, `missingAlignment`, `unsupportedLanguage` and `scoreUnavailable`. All fallbacks have unit gain. JSON stores `emotionArc` records with times in seconds and the source as a string.

Use the updated C99 reader for v3. Old tracks retain their original byte layout with the arc off. The reader checks record lengths, bounds, ordering, gain and source before moving to the first sample. The samples already include the intensity change. A player needs no language model.

## Local checks

On macOS 27.2.1 with the installed English paragraph scheme, the example yielded gains of 1.41 and 0.55. Eight of eight constructed English sentences changed in the expected direction. Every fixture includes a cue word, so this small result measures the combined heuristic. The regression test permits up to 20% relative deterioration on scored sentences and reports unavailable counts. Japanese had no available sentiment scheme on this machine. Both Japanese sentences retained unit gain, leaving direction agreement unmeasured. A [kana line](Kana.md) with two sentences aligned with its two text lines, and the Japanese word lists matched five constructed sentences as expected, including 少年 not matching 少し. Model availability and scores can differ across installations. The tests also check unchanged disabled output, v3 binary and JSON round trips, C sampling, corrupt data and closure constraints across all twelve labels.

# Japanese kana timing · 0.2 source preview

A kana reading and a tempo become a timed line for the same baker, editor and stream as English input. The tool reads no audio and produces none. Timing comes from the text and the numbers you supply.

## Try it without audio

Expand **Kana timing** in the inspector and choose **Create Line from Kana…**. Click **Try Demo**, keep 0.15 seconds per mora and choose **Create Line**. The new line replaces the current one, sets the style language to Japanese and supports Undo. Scrub across いっぱい to see the lips stay closed through the doubled consonant.

From the project root:

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build/kana
"$cli" kana Examples/Kana.txt --mora 0.15 --lead 0.1 --tail 0.2 --out build/kana/line.speech-info.json
"$cli" bake build/kana/line.speech-info.json --emotion happy --out build/kana/line.facetrack
"$cli" inspect build/kana/line.facetrack
```

[Kana.txt](../Examples/Kana.txt) holds 18 morae and two pauses. At 0.15 seconds per mora with the two silences the line lasts 3.9 seconds and bakes to 235 frames.

## Writing the reading

Use hiragana or katakana. Write the line as it is spoken, so the particles は and へ become わ and え. Kanji, Latin letters and digits are rejected with the position of the first unsupported character.

- Spaces and line breaks are ignored. `、` adds a pause of two morae inside the current spoken group. `。`, `！`, `？` and `…` add a sentence pause of four morae. Pauses at the start or end of the text are dropped. Use `--lead` and `--tail` for silence there.
- `っ` holds the following consonant for one mora. `ん` takes the place of articulation of the next consonant. `ー` lengthens the previous vowel by one mora.
- Small `ゃゅょ` and `ぁぃぅぇぉ` join the previous kana, as in きゃ, しゅ, ふぁ and てぃ, and add no mora.
- An apostrophe after a mora marks the accent nucleus, as in `みな'さん`. Its vowel is written with primary stress, which drives the brow and head accent. Unmarked text has no accents.

## Timing

Choose exactly one timing source.

| Option | Meaning |
| --- | --- |
| `--mora <seconds>` | Every mora lasts this long, 0.04–2 seconds. The line length follows from the text. |
| `--duration <seconds>` | The morae and pauses share the line equally after the lead and tail silences. |
| `--ends <ends.json>` | A JSON array with one end time in seconds for every mora and pause, for timings from an upstream aligner. The first unit starts at the lead time. |

Each mora needs at least 40 ms. A consonant takes the first 45% of its mora, up to 80 ms, and a palatal glide the next 20%, up to 40 ms. The vowel takes the rest. At the 40 ms limit a consonant lasts 18 ms, which is longer than one 60 Hz frame, so every contact is sampled at least once. Times are rounded to whole microseconds.

In Swift, `KanaTiming.units(_:)` returns the parsed morae and pauses and `KanaTiming.line(kana:timing:lead:tail:)` returns the encoded line.

## Sounds and mouth shapes

The output is a normal `speech-info.json` with `duration`, `visemes`, `phonemeTrack`, a `phonemes` summary and `"language": "ja"`. Both lanes share the same boundaries. The `source` of each segment is its kana.

| Sound | Phoneme | Viseme |
| --- | --- | --- |
| あ い う え お | `AA IY UW EH OW` | `aa ih ou E oh`. う uses weight 0.7 because it is less rounded than the English vowel. |
| ぱ ば ま rows, ゔ | `P B M` | `PP` with the full lip closure |
| か が rows | `K G` | `kk` |
| さ ざ rows, つ | `S Z TS` | `SS` |
| し じ ち | `SH JH CH` | `CH` |
| た だ な rows | `T D N` | `DD` |
| ら row | `R` | `DD` at weight 0.8. The Japanese tap has no lip rounding. |
| は row | `HH` | The following vowel's shape at half weight |
| ふ | `PH` | `ou` at weight 0.9. This bilabial fricative never requests the F/V lip-to-teeth contact. |
| や row, palatal glide | `Y` | `Y` |
| わ, うぃ | `W` | `ou` at weight 0.8 |
| ん | `M`, `NN` or `NG` | `PP` before ぱ ば ま rows, `DD` before alveolar sounds, `kk` before か が rows, otherwise `kk` at weight 0.6 |
| っ | The next consonant, or `Q` | That consonant's shape, or `sil` before a vowel, は row or the end |
| `、` and `。` | `pau` and `sil` | `sil` |

The comma pause is labelled `pau` so that [sentence intensity](EmotionArcs.md) keeps it inside one spoken group. Only the sentence pause starts a new group.

## Local checks

`swift test -j 3 --filter "kana|japanese|syntheticEnglish"` runs eight tests.

- A reading with 24 lip contacts, including みゃ, いっぱい, さんぽ and しんぶん, was baked at 40, 70, 120 and 200 ms per mora with all twelve expressions at full intensity and doubled jaw and lip activity. All 1,152 contacts were sampled, with 3,912 closed frames in total and at least one frame per contact. Every sampled frame had the mouth closed, the jaw at zero and both lip presses at 0.85. No frame used the lower-lip roll.
- A seeded English line of 400 random segments with 121 contacts as short as 16.7 ms kept 5,772 bilabial and 3,804 labiodental frames closed across the twelve expressions. No contact went unsampled.
- ぱぱぱぱぱぱ at 150 ms per mora gave six jaw peaks and a closure before each. あいうえお gave the widest jaw on あ, the most lip stretch on え followed by い, the most pucker on う and the most funnel on お.
- A two-sentence reading with a comma aligned with two lines of ordinary Japanese text. The two ranges matched the mora boundaries to within a microsecond.
- Equal mora lengths agreed to within 2 µs. Katakana, decomposed voiced marks and hiragana gave the same morae.

These checks cover timing and authored mouth shapes on the procedural mask. Vowel devoicing, pitch accent beyond the marked nucleus and regional timing are not modelled. Review by a Japanese speaker and on character rigs remains open.

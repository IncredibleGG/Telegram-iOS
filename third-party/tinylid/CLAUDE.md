# tinylid

Our spoken language identification (Rust, a 4-bit Whisper-tiny encoder, in-house). The composer's dictation and on-device
message transcription use it to pick the language, and to correct the pick, for every language:
`submodules/TelegramUI/Components/Chat/ChatInputDictationEngine` (`TinyLIDModel.swift` is the Swift side of its C API).

- **It is part of tinyasr** since `4e02e90` (2026-12-16), and in the app since tinyasr's `e20edf8` (the 2027-01-02 bump):
  the code is `third-party/tinyasr/tinyasr/src/lid/`, the header `tinyasr/include/tinylid.h`, the model
  `tinyasr/models/tinylid.bin.gz`, the module `//third-party/tinyasr:TinyLID`. **Nothing is built from this directory.** The
  submodule `tinylid/` (`https://github.com/dkaraush/tinylid`, the crate on its own, last at `dc720ee`) is only its history.
- **Don't build it beside tinyasr:** both archives would define the same `tinylid_*` functions, and ld64 links whichever
  it comes to first, without an error.
- **The model of `e20edf8`** (3.88 MB gzipped): **79 classes**: 77 languages, Kurdish as two (`ku-Sorani`,
  `ku-Kurmanji`), and `other` (the library's guide counts 78). New since `dc720ee`: af, am, as, az's neighbours ba and tk,
  be, gu, ky, ml, my, ne, or, pa, si, sw, tg, tt, and Kurdish. The dictation's labels are languages, so a variant's class
  counts for its language (`TinyLIDModel.labelled`: "ku"), and a message is written in the variant heard
  (`TinyLIDModel.heardVariant`, as Android's `variant()`); a live dictation in the one picked.
  - **Against `dc720ee`'s, on the test clips** (macOS voices, one clip a language): the same top language for all at full
    length. Chinese as sure (0.97–0.98 from 1 s on). **English less**: `en.wav` 0.49 at 1 s and 0.76 at its end (0.93,
    0.96), `en-short.wav` 0.35 and 0.59 (0.87, 0.94), Burmese and Sinhala next; Russian after English needs longer to
    take over (0.23 at 10 s of `en-short` + `ru-long`; 0.93). Not measured on people's voices. The bars are Android's, which
    runs this model (`SpeechVerdict.bar`).
  - Files of older versions still load (`dc720ee`'s gives the same scores to about 0.004), so the one on a device serves
    until the server's newer one is in; it is updated on any network (`downloadUpdates`).
- **`tinylid_restrict`** (`TinyLIDModel.restricted(_:to:)`, since `dc720ee`): a language outside the list given gives its
  probability to its closest listed one, Ukrainian with only `ru` counting as Russian, Cantonese with only `zh` as Chinese,
  else to `other`; for the user's own speech only. "ku" in the list keeps both variants
  (`TinyLibrariesTests.testRestrictingFoldsUkrainianOntoRussian`, `testRestrictingToKurdishKeepsItsVariants`).
- **No silence class:** tinylid hears only what `SpeechTrim` passes as speech.
- It reads only the first 30 s of the audio it is given. `exact = 1` pads to 30 s as in training, which is a fixed
  cost; the dictation uses `exact = 0`.
- **Before:** `dc720ee` (2026-11-23), 59 languages and `other`, the first with Polish and Arabic; `68b7c9d` (2026-11-12),
  v12: 15 languages and `other` (de, en, es, fa, fr, it, ja, km, ko, pt, ru, uk, uz, yue, zh); v7: 125 and `nospeech`.

## Timings (host, `TinyLibrariesTests.testTimings`, single thread)

| audio | `e20edf8`, M4: `exact = 0` | `exact = 1` | `dc720ee` and before, M5 Max: `exact = 0` | `exact = 1` |
|---|---|---|---|---|
| 2 s | 7 ms | 141 ms | 19 ms | 372 ms |
| 10 s | 40 ms | 150 ms | 123 ms | 468 ms |
| 30 s | 175 ms | 173 ms | 456 ms | 468 ms |

The dictation re-checks a growing window for its first 30 s, which is why overdue checks collapse into one (the engine's
`CLAUDE.md`).

## Bumping

It comes with tinyasr: `third-party/tinyasr/CLAUDE.md`.

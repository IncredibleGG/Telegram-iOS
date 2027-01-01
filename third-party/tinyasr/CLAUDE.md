# tinyasr

Our on-device speech recognizer (Rust, Zipformer2; `https://github.com/dkaraush/tinyasr`, in-house), vendored as the
submodule `tinyasr/` and built from source by `BUILD` (no cargo). The composer's dictation and on-device message
transcription use it, instead of Apple's recognizers, for every language a server pack lists:
`submodules/TelegramUI/Components/Chat/ChatInputDictationEngine` (`TinyASR.swift` is the Swift side of
`tinyasr/include/tinyasr.h`). **tinylid is part of it** since 2026-12-16 (`TinyLIDModel.swift` is the Swift side of
`tinyasr/include/tinylid.h`; its history is in `third-party/tinylid/CLAUDE.md`).

- **Pinned:** `e20edf8` (2026-12-19), **version 9** (below). Before: `58acbfd` (2026-11-24, version 6), `5a2c076`
  (2026-11-21, version 3). **LuminaGram's own pin:** the one Telegram for Android 13.5.0 ships; the official iOS
  release-13.5 is still at `58acbfd`. In a merge from upstream keep the newer of the two, with the code that goes with it.
- **`e20edf8` (version 9, the 2027-01-02 bump):**
  - **One archive for both libraries.** `:tinyasr_archive` defines tinylid's functions too, so `:TinyLID` is a module of
    this package over the same archive and `third-party/tinylid` builds nothing. Two archives with the same `tinylid_*`
    names would link without an error, each call going to whichever archive ld64 came to first.
  - **38 packs** (`tinyasr/models/`, 8 before): Chinese (`zh`: `zh-Hans`, `zh-Hant`, no plain `zh`), Cantonese (`yue`),
    Japanese (`ja`, `ja-Hira`, `ja-Kana`), Korean, Vietnamese, Hindi, Turkish, Polish, … `:models` has those the tests
    read. Labels the packs write in several codes now include `zh` (default Simplified), `ku` (`ku-Kurmanji`, `ku-Sorani`)
    and `no` (`no-Bokmål`, `no-Nynorsk`). Files are TZF3 to TZF7; the version-6 files still load (all 8, with the old and
    the new Silero VAD), so packs on the device go on working until the server's newer ones are in. Seven of the eight are
    the same files; `ar`, `silero_vad.onnx` and `tinylid.bin` changed.
  - **Chinese and Japanese come a character a unit**, each with its own times and `"join": true`; punctuation stays with
    the character before, a Latin word or a number is one unit. `TinyASRWord.append` makes each a segment of its own
    (Khmer's syllables still extend their word's), so the trim handles and the highlight work by character.
  - **A file's audio comes in pieces:** `tinyasr_file_new` takes none, then `tinyasr_file_push` and, at the end,
    `tinyasr_file_finish`; `tinyasr_file_next` answers NULL when it needs more (before `finish`) or has written it all.
    `TinyASRFile` still pushes everything at once: at this commit a piece that ends in the silence right before someone
    speaks loses their first word (the English clip's "Hey," in 2 of 61 offsets with 3 s pieces, as Android feeds them;
    fixed upstream later, `149ae34`). Given whole, 17 of 20 files came out byte for byte as on `58acbfd`, the others with
    the same text and other times. A 20-minute file: 11.8 s (14.9 before), its first text after 0.19 s (1.7 before),
    372 MB at the peak (364 before; the M4, 2 threads).
  - `tinyasr_session_new` has a last argument, `low_cpu`: fewer, greedy re-decodes of the open sentence, for slow phones
    (Android's low and middle classes). The app passes 0: a session re-decodes the less the slower it runs (its clock,
    below). **Mandarin costs about 2.5 times Russian** (live, one thread on `dotprod`, the M4: 0.45–0.49 of real time
    against 0.19). With the clock and the counted time 2.2 to 3 times as long, a guess at the oldest phones that run
    tinyasr: 0.54–0.61, the text up to 3 s late at a sentence's end, 2–4 s for the stop (with `low_cpu` 0.35–0.43 and up to
    2.2 s). Not measured on a phone.
  - **In the library, not used by the app:** context biasing (`tinyasr_session_set_context`, `tinyasr_file_set_context`:
    words to expect), paragraphs (`tinyasr_set_para` with the tinypar model; then a stream's finish may send a `replace`
    event, which `TinyASREvent.parse` skips), `tinyasr_load_file`, tinylid on Silero VAD's speech (`tinylid_set_vad`,
    `tinylid_speech`; the dictation finds speech by energy, `SpeechTrim`) and on threads. The server may list tinypar:
    `SpeechModelCatalog.paragraphsMarker` keeps it from being taken for a pack.
  - **Known upstream, fixed after this commit** (the next pin's reasons; version 10 changes the C API again: one language
    a session, errors with a reason): a first word lost after a sentence cut (`aa5c5a7`), the rest of an unspaced phrase
    lost when it starts before a cut (`0c011db`; not seen in eight Mandarin recordings of 40–60 s, live or file, whose
    texts were as good as the later version's), long live sessions that find no sure sentence end (`e05a48a`).
- **`58acbfd` (version 6, the 2026-11-24 bump, the guide of 2026-11-24):**
  - TZF4–6 files: a per-language decoder vector (a dialect or script code shapes the output), models without English
    (`fr-de`), each language's writing rules (Chinese timed per character, its own sentence ends `。？！`). TZF1–3 still
    load. New packs: `ar` (`ar` and eleven dialects: `ar-EG`, `ar-Levantine`, `ar-Gulf`, `ar-IQ`, `ar-MA`, `ar-DZ`,
    `ar-TN`, `ar-LY`, `ar-SD`, `ar-YE`, `ar-MR`), `id-ms` (`id`, `ms`), `fr-de` (`fr`, `de`); `TinyLibrariesTests
    .testEveryPackNamesItsLanguages`. Full-context passes 1.5–2x faster; a new `src/pool.rs` (the glob takes it).
  - **No fixed list of languages any more** (`TinyASRLibrary.languages` is gone): the server lists only files this
    version reads, and a pack names its languages, so `SpeechModelCatalog` offers a pack in any language.
  - **A two-language stream can lose one language's text** (seen on the bump, 2026-11-24; **in version 3 as well**):
    English then Russian in one `en,ru` session on the wall clock came back without the Russian half (72 of 217
    characters) or without an English sentence (176), about 1 run in 5 at load, never on the frozen clock. The engine's
    `DictationReplayTests.testAFallbackChangesNothingForEnglishThenRussian` catches it under load (it compares two
    dictations); the target is `exclusive` for that reason. Not fixed in tinyasr (report upstream); the app no longer
    runs a session in several languages (the user: "It is important that we pass only one language to tinyasr").
  - A joined unit extended the previous word's segment (`TinyASRWord.append`): right for Khmer syllables; a Chinese
    sentence (every unit joined) would have been one word. Since the 2027-01-02 bump its characters are segments (above).
- **`5807974` and `5a2c076` (version 3, 2026-11-21 bump):**
  - **A pack names its languages** (TZF3 files; the library knows none of its own): `tinyasr_lang_count` /
    `tinyasr_lang`, `TinyASRModels.languages`. en-ru-uk is `en, ru, uk`, en-es-it-pt `en, es, it, pt`, en-fa `en, fa`,
    en-km `en, km`; **the Uzbek pack `uz` (replacing `en-ru-uz`, no Russian) is `en, uz-Latn, uz-Latin-Russian,
    uz-Cyrl`**: Latin, its "Mixed" (Latin with Russian words), Cyrillic. There is no plain `uz`, and tinyasr ignores
    codes a pack lacks (falling back to all of its own), so tinylid's "uz" must become one of them:
    `TinyASRLanguageCodes` maps a label to the pack's code (the label itself where the pack has it; else the person's
    preference; else the Latin one) and a code back to its label ("uz-Cyrl" → "uz": language events, the current
    language). Since 2026-11-24 the picked variant, else the model's default (Latin for Uzbek; the engine guide's
    "Labels and a pack's codes"); until then Uzbek by keyboard, else Latin. A server record
    listing the scripts reads as "uz" (`SpeechModelRecord.labels`). Tests: `TinyLibrariesTests
    .testEveryPackNamesItsLanguages`, `testUzbekRunsInTheScriptAsked`, `EngineValuesTests.testALabelIsThePacksCode`.
  - **A last word cut off mid-thought ends "..."**: in a pause where the end-of-turn head says the speaker goes on
    (partials), and at the end of a recording whose last sentence it takes as unfinished (a stream's finish, a file),
    which a recording stopped right after the last word often is: the English test clip, one whole sentence, now ends
    "…read a book...". Kept as tinyasr writes it, in dictation and messages (the user, 2026-11-21: "Keep tinyasr's
    '...'").
  - The version-2 files (TZF1, TZF2) still load. The app now asks the server for the version-3 list (`registerClient`
    sends `tinyasr_version()`); a server without a version-3 line serves version 2's, which this library reads.
  - Two C functions more (18, from `5807974`). The threads' spin between steps changed, and live sessions run their
    re-decodes' beam search on the calling thread.
  - **A live stream works harder for its lower latency** (`5a2c076`, `session.rs`; the review of the update, I2): the
    open sentence is re-decoded every 0.32 s of new speech (was 2.5 s), capped by the gap rule at about a third of the
    audio's time, and a sentence's words are final only after 1.5 s more audio and two re-decodes that agree (so they
    stay dimmed longer); a stream's finish and a file's end run one more end-of-turn pass. More CPU and heat while
    dictating, and a switch's replay or a stand-in's catch-up of a long capture takes longer. The host's and the Duo's
    numbers in these guides were measured on `054bd19`; the benchmark (`-tinyasr-benchmark`) measures the new cost.
  - A record's line is its labels' (`SpeechModelRecord.line`), so a version-3 record listing the Uzbek scripts is the
    line of version 2's en-ru-uz: a downloaded en-ru-uz serves until the new file is in, as any update of a line does.
- **`054bd19` (2026-11-19):** multi-threading, below; `c46d0d5` "1.5x faster, 40% less ram usage".
- **`c46d0d5`:** the integer kernel is picked at runtime, `i8mm` (`smmla`), else `dotprod`, else plain NEON (before:
  `dotprod`, else floats); int4 weights stay int4 in memory (~46 MB loaded for a 38 MB model). Nothing to call.
- **`054bd19`, threads (opt-in):** `tinyasr_set_threads(m, n)` (the library's own n - 1 extra threads) or
  `tinyasr_set_parallel_for(m, f, user, n)` (the host's pool), set on the models while nothing runs on them (right
  after `tinyasr_load`); a file's results are the same to the bit for any n. Without either, every call runs on the
  caller's thread. n sets how finely tinyasr splits a step (about four tasks a thread, `par.rs`'s `block_rows`), **not
  how many run at once**: that is the parallel-for's. **The app uses `tinyasr_set_parallel_for` on GCD**
  (`TinyASRModels(threads:)`), with n = the performance cores (`DictationDeviceCapability.tinyASRThreads`,
  `hw.perflevel0.physicalcpu`: 2 on an iPhone, 6 on the M5 Max), set in the models' init, as the header advises for
  Apple, and **runs at most n of a step's tasks at once** (per step: two sessions stepping at once each run theirs;
  `TinyASRParallelism.capped`: `concurrentPerform` over n workers, the
  caller among them, each taking the step's tasks one at a time; the review of the threads change, I1). The header's
  own GCD sample (`dispatch_apply_f` over all the tasks) ran up to 11 at once at n = 2 on the host, on any free core,
  which on a phone means efficiency cores too (`testAtMostThreadsTasksRunAtOnce`). GCD still picks the cores. Why not
  the library's own threads:
  - **QoS:** a pthread doesn't inherit its creator's QoS on Darwin: created from a user-initiated queue it runs at
    `default` (probe, 2026-11-19), and a step waits for its slowest part. `dispatch_apply`'s workers run at the caller's
    QoS (user-initiated → user-initiated, utility → utility). Every caller of tinyasr is user-initiated.
  - **Speed:** the same on the host, uncapped. Alternating in one process, best of 3, at load average 50–64: file mode
    1.8–2.3x with either; streaming 1.0–1.5x with either (its steps are small). Capped at 6: file about 1.45–1.5x,
    streaming about 1.2x. On the iPhone Duo at n = 2 (the engine guide's benchmark): a 30 s file 0.54 s on one
    thread, 0.34 s capped at the same CPU, 0.31 s uncapped at 60% more CPU, which also once held a live push for
    978 ms.
  - A dictation cancels a message transcription when it starts (`LocalMessageTranscription`), so the two rarely run
    together; GCD would let each split its steps, where the library's own threads run one parallel step at a time.
- **A stream's partials depend on the wall clock:** a session re-decodes the open sentence again after twice the audio
  its last re-decode took (`session.rs`), timed by the clock `tinyasr_session_new` is given (NULL: `Instant`). So how
  fast the device is, threads or not, changes the partials a stream writes, though not a file. `TinyASRStream`'s
  `clock: .frozen` (a clock that returns 0) paces re-decodes by the audio alone, for tests that compare streams.
- **Version 9** (`tinyasr_version()`, `TinyASRLibrary.version`, what the app sends for the model list, so the app
  asks for the version-9 list by itself, at once after an update; `TinyLibrariesTests.testVersionIsNine`. The header's own
  comment still says 8). Model files are checked when loaded:
  a corrupt one, or one made for another version, makes `tinyasr_load` return NULL with the reason (the library's
  `fileDidNotLoad` then removes it and downloads it again, `maxBadCopies`). Every function accepts NULL and does
  nothing. The API is otherwise unchanged.
- **License:** from `1e71924` the crate and its model files carry GPL-3.0-or-later (`tinyasr/LICENSE`; before, no
  license). It is our own code, so the GPL does not bind the app (the user, 2026-11-21: "It's our own code. GPL does
  not apply."); nothing to settle. (That is Telegram's view of its own code. For LuminaGram: `e20edf8` is
  GPL-3.0-or-later; upstream is Apache 2.0 from `ded454f`, 2026-12-29.)
- **`d5765bd` (the previous pin) added three things:**
  - `tinyasr_version()` (then 1);
  - a `beam` for the full-context passes: 4 by default, 1 greedy. The app passes `DictationDeviceCapability.beamWidth`:
    4 with `dotprod`, else 2;
  - an en-ru-uk retrained as TDT with an LSTM decoder (33.4 MB gzipped), which the earlier pin likely can't read.
- **The app passes one language per session or file** (the user, 2026-11-24/25; the engine guide's "Routes"). The
  library takes several (`"ru,en"`): every full-context pass decodes in each and keeps the surest,
  that many times the cost.
- **A pack's languages** are read from the file: TZF3's named codes (version 3, above); before, `lang.K` codes (from
  `en-ru-uz` on), and older files by their count (`d9acbd3` knew only the count, so it would load `en-ru-uz` as
  en-ru-uk).
- **A session in languages its pack lacks** silently runs in the pack's own languages (codes it lacks are ignored):
  `TinyASRStream` and `TinyASRFile` map the labels to the pack's codes first (none: refused) and check
  `tinyasr_session_lang` / `tinyasr_file_lang` against those codes.
- **Words may carry `"join": true`:** written without a space before them (Khmer syllables, each with its own times;
  `TinyASRWord.joinsPrevious`).
- **Build flags** (`BUILD` explains each): `-Copt-level=3 -Ccodegen-units=1 -Cpanic=abort`, no LTO, features
  `std` + `c-api`, edition 2024. `std` is required: without it the crate brings its own allocator and panic runtime,
  which collide with the other Rust archives'. With `std`, `i8mm` and `dotprod` are detected at runtime
  (`is_aarch64_feature_detected!`); `TINYASR_KERNEL=f32|scalar|neon|dot|i8mm` forces a kernel (one the CPU lacks is
  ignored), and `INT8_DOT=0` now means `f32`, not the path of a phone without `dotprod` (that is `neon`).
- **A panic aborts the app.** Model files that aren't valid are rejected with an error (`tinyasr_load` returns NULL;
  `TinyLibrariesTests.testTruncatedModelIsRejectedNotFatal`), but a bug inside the library is a crash.
- **Models** (`tinyasr/models/`, 38 packs; those the tests read are exposed as `:models`, gzipped, listed by name in
  `BUILD`): `en-ru-uk`, `en-es-it-pt`, `uz` (since `5807974`; `en-ru-uz` before), `en-fa`, `en-km`, `ar`, `id-ms`, `fr-de`,
  `zh`, `yue`, `ku`, `nl-sv-no-da-is-af` (`.tzf.gz`, 30–40 MB each), `silero_vad.onnx.gz` (every pack needs it) and
  `tinylid.bin.gz`. They are the same files the server lists (`messages.getTranscriptionModels`,
  `docs/superpowers/specs/2026-11-16-tinyasr-server-models-design.md`). **No build embeds them**: the app downloads
  them, and only the engine's host tests read them here (unzipped with the engine's `Gunzip`).

## The archive

- **One archive:** `:tinyasr_archive` is tinyasr itself as a `rust_static_library` (`libtinyasr.a`), with its C APIs
  exposed as the `TinyASR` (`tinyasr/include/tinyasr.h`) and `TinyLID` (`tinyasr/include/tinylid.h`) modules. The Catalyst
  build makes it with `catalyst-build/native-scripts/tinyasr.sh`.
- **No Silero shim any more** (2026-11-17). The dictation finds speech by energy (`SpeechTrim`, the integration guide's
  §5), so our `vad/` crate (`tgvad_*`) is gone. `silero_vad.onnx` is still downloaded: tinyasr runs it inside its own
  sessions.
- **Check after any BUILD change:** `./build-input/bazel-9.2.0-darwin-arm64 build //third-party/tinyasr:tinyasr_archive`,
  then `nm --no-llvm-bc -gU bazel-bin/third-party/tinyasr/libtinyasr.a | grep ' T _tinyasr_' | sort -u | wc -l`.
  Expect all 26 functions of `tinyasr.h` (18 at `58acbfd`), and 12 with ` T _tinylid_` (`tinylid.h`'s 14 less the two
  for wasm, `tinylid_alloc` / `tinylid_dealloc`). Apple's `nm` needs `--no-llvm-bc` for Rust 1.98's objects.

## Timings (host, Apple M5 Max, `TinyLibrariesTests.testTimings`, single thread)

An earlier pin, on a quiet Mac:

| | real-time factor | load |
|---|---|---|
| `ru.wav` (5.15 s), `dotprod` path | 0.066 | en-ru-uk 27 ms |
| same, `INT8_DOT=0` (then the path of a device without `dotprod`) | 0.163 | |

The `054bd19` bump (2026-11-19), old and new pins side by side, `testTimings` alone, 3 runs each one at a time, but on a
Mac at load average 50–70 (runs of one setting spread up to 4x, so only the order holds; re-measure on a quiet one),
best of 3: `054bd19` i8mm (the M5's pick) 0.068, `dotprod` 0.095, plain NEON 0.133; `1e71924` `dotprod` 0.089, floats
0.257.

Run it alone with `--test_filter=TinyLibrariesTests/testTimings --test_output=all --nocache_test_results`, and with
`--runs_per_test=N` add `--local_test_jobs=1`: bazel otherwise runs the N at once and they share the cores.

## Bumping the submodule

Re-run `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/Chat/ChatInputDictationEngine:ChatInputDictationEngineTests --test_output=errors`
(it loads the real models and transcribes the clips), and update the commit above. Its real-time replays are
sensitive to load: on a busy Mac add `--test_timeout=1500`, and rerun a failing replay alone
(`--test_filter=DictationReplayTests/<name> --runs_per_test=6 --local_test_jobs=1`) before calling it the bump's.
A new model file goes into `BUILD`'s `:models` list by name. A new `tinylid.bin` can move the replays' verdicts (the
clips are macOS voices; `e20edf8`'s is less sure of their English than `dc720ee`'s, `third-party/tinylid/CLAUDE.md`):
change the clips a test plays, not the bars, which are Android's too. The version the app sends is
tinyasr's own (`tinyasr_version()` → `ChatInputDictationModels.registerClient` → TelegramCore's
`setTranscriptionModelsClient`): a bump whose library reads newer model files raises it by itself, and the server
serves a line only to clients at or above the version it started at, so released apps keep getting files they can read.

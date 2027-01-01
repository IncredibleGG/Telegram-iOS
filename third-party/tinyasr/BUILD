load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_static_library")

# tinyasr (https://github.com/dkaraush/tinyasr, the submodule in ./tinyasr): on-device streaming speech recognition,
# used by the composer's dictation (submodules/TelegramUI/Components/Chat/ChatInputDictationEngine), and tinylid,
# spoken language identification, which is part of it since 2026-12-16. See CLAUDE.md.
#
# Pinned, not inherited. rules_rust follows Bazel's compilation mode, so under --configuration=debug_* the recognizer
# would otherwise compile at -Copt-level=0 and fall far behind real time.
#
# NO -Clto, deliberately (the crate's own Cargo profile asks for thin LTO, which is for cargo builds). Every
# rust_static_library in the app embeds the same std object members, and ld64 pulls an archive member only to resolve
# a still-undefined symbol, so the app links ONE std shared by all the Rust archives. LTO would internalize std into
# this archive's objects and duplicate it.
#
# -Cpanic=abort: a panic cannot unwind across `extern "C"` anyway. Consequence to know: a tinyasr bug is an app crash.
#
# The `std` feature is required, not only for speed: without it the crate compiles its own `#[global_allocator]`,
# `#[panic_handler]` and `rust_eh_personality`, which would collide with the other archives'. With `std` it also
# detects `dotprod` at runtime, so no target-feature flag is needed and older chips take the f32 path.
_TINYASR_FLAGS = [
    "-Copt-level=3",
    "-Ccodegen-units=1",
    "-Cpanic=abort",
]

# The archive the app links: both C APIs (`tinyasr/include/tinyasr.h`, `tinyasr/include/tinylid.h`), one copy of the
# crate and of std. Nothing else may define `tinylid_*`: the separate tinylid crate (third-party/tinylid) has functions
# of the same names, and with two archives ld64 silently links whichever it comes to first.
rust_static_library(
    name = "tinyasr_archive",
    crate_name = "tinyasr",
    crate_root = "tinyasr/src/lib.rs",
    srcs = glob(["tinyasr/src/**/*.rs"]),
    crate_features = [
        "std",
        "c-api",
    ],
    edition = "2024",
    rustc_flags = _TINYASR_FLAGS,
    version = "0.1.0",
)

objc_library(
    name = "TinyASR",
    module_name = "TinyASR",
    enable_modules = True,
    hdrs = [
        "tinyasr/include/tinyasr.h",
    ],
    deps = [":tinyasr_archive"],
    visibility = ["//visibility:public"],
)

# The same archive's language identification, as the module the engine imports it by.
objc_library(
    name = "TinyLID",
    module_name = "TinyLID",
    enable_modules = True,
    hdrs = [
        "tinyasr/include/tinylid.h",
    ],
    deps = [":tinyasr_archive"],
    visibility = ["//visibility:public"],
)

# The models the engine's tests read, gzipped: the recognizer packs (not all 38), the voice activity model every pack
# needs, and tinylid's. The same files the server lists (messages.getTranscriptionModels). For the engine's host tests
# only: no build embeds them; the app downloads them.
filegroup(
    name = "models",
    srcs = [
        "tinyasr/models/ar.tzf.gz",
        "tinyasr/models/en-es-it-pt.tzf.gz",
        "tinyasr/models/en-fa.tzf.gz",
        "tinyasr/models/en-km.tzf.gz",
        "tinyasr/models/en-ru-uk.tzf.gz",
        "tinyasr/models/fr-de.tzf.gz",
        "tinyasr/models/id-ms.tzf.gz",
        "tinyasr/models/ku.tzf.gz",
        "tinyasr/models/nl-sv-no-da-is-af.tzf.gz",
        "tinyasr/models/silero_vad.onnx.gz",
        "tinyasr/models/tinylid.bin.gz",
        "tinyasr/models/uz.tzf.gz",
        "tinyasr/models/yue.tzf.gz",
        "tinyasr/models/zh.tzf.gz",
    ],
    visibility = ["//visibility:public"],
)

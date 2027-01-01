load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

# LuminaGram: what is behind our own transcribe button when its engine is TinyASR: the models from our mirror (checked,
# resumable), the choice of the language, and the recognition. Foundation only, so it runs as a host test with the real
# models:
# `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/Chat/LuminaSpeechEngine:LuminaSpeechEngineTests`.
# The library itself is wrapped by ChatInputDictationEngine, which the official dictation uses.
swift_library(
    name = "LuminaSpeechEngine",
    module_name = "LuminaSpeechEngine",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine",
        "//third-party/tinyasr:TinyLID",
    ],
    visibility = [
        "//visibility:public",
    ],
)

filegroup(
    name = "test_data",
    srcs = glob([
        "Tests/Clips/*.wav",
        "Tests/Data/*.json",
    ]),
)

swift_test(
    name = "LuminaSpeechEngineTests",
    # Alone, as ChatInputDictationEngineTests: both load models and use every fast core.
    tags = ["exclusive"],
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    data = [
        ":test_data",
        "//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine:clips",
        "//third-party/tinyasr:models",
    ],
    deps = [
        ":LuminaSpeechEngine",
        "//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine",
    ],
)

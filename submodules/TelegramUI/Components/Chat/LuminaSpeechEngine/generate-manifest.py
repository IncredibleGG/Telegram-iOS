#!/usr/bin/env python3
"""Writes Sources/LuminaSpeechManifest+Files.swift from the mirror's manifest (Tests/Data/manifest-<pin>.json).

When third-party/tinyasr moves to another commit: put the manifest of that commit in Tests/Data, name it below and in
Tests/LuminaSpeechManifestTests.swift, and run this script. The tests compare the Swift file with the manifest.
"""
import json
import os

MANIFEST = "manifest-e20edf8d.json"

here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "Tests", "Data", MANIFEST), encoding="utf-8") as source:
    manifest = json.load(source)


def quoted(text):
    return json.dumps(text, ensure_ascii=False)


lines = [
    "// Written by generate-manifest.py from Tests/Data/%s. Do not edit." % MANIFEST,
    "",
    "extension LuminaSpeechManifest {",
    "    /// The commit of tinyasr these files are for, and the version of the library at it.",
    "    public static let pin = %s" % quoted(manifest["pin"]),
    "    public static let libraryVersion: UInt32 = %d" % manifest["libraryVersion"],
    "",
    "    public static let models: [LuminaSpeechModel] = [",
]
models = sorted(manifest["models"], key=lambda model: model["file"])
for index, model in enumerate(models):
    kind = {"asr": "recognizer", "vad": "voiceActivity", "lid": "languageIdentifier", "par": "paragraphs"}[model["kind"]]
    languages = ", ".join(quoted(language) for language in model.get("languages") or [])
    lines.append(
        "        LuminaSpeechModel(file: %s, kind: .%s, languages: [%s], gzSize: %d, gzSha256: %s, rawSize: %d, rawSha256: %s)%s"
        % (quoted(model["file"]), kind, languages, model["gzSize"], quoted(model["gzSha256"]), model["rawSize"], quoted(model["rawSha256"]), "," if index + 1 < len(models) else "")
    )
lines += [
    "    ]",
    "",
    "    /// What tinylid says → the recognizer for it, and the code to run it in.",
    "    static let targets: [String: Target] = [",
]
targets = sorted(manifest["lidToPack"].items())
for index, (label, target) in enumerate(targets):
    lines.append("        %s: Target(file: %s, code: %s)%s" % (quoted(label), quoted(target["file"]), quoted(target["code"]), "," if index + 1 < len(targets) else ""))
lines += [
    "    ]",
    "",
    "    /// What tinylid can say that no recognizer writes.",
    "    public static let labelsWithoutPack: Set<String> = [%s]" % ", ".join(quoted(label) for label in sorted(manifest["noPack"])),
    "}",
    "",
]
with open(os.path.join(here, "Sources", "LuminaSpeechManifest+Files.swift"), "w", encoding="utf-8") as output:
    output.write("\n".join(lines))

#!/usr/bin/env python3
"""Regenerate TinyASRModelCatalog.generated.swift from the bundled manifest."""

from __future__ import annotations

import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "TinyASRModels" / "tinyasr" / "manifest.json"
OUTPUT = (
    ROOT
    / "Packages"
    / "ZDRKit"
    / "Sources"
    / "ZDRProtocol"
    / "TinyASRModelCatalog.generated.swift"
)


def quoted(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def main() -> None:
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    lines = [
        "// Generated from tinyASR model metadata; keep in sync with scripts/tinyasr-models.sha256.",
        "// tinyASR and its model files are GPL-3.0-or-later (see TinyASRModels/tinyasr/LICENSE.tinyasr.txt).",
        "import Foundation",
        "",
        "internal struct TinyASRPackDescriptor: Sendable, Equatable {",
        "    let id: String",
        "    let fileName: String",
        "    let languages: [String]",
        "}",
        "",
        "internal enum TinyASRModelCatalog {",
        f"    static let upstreamRevision = {quoted(manifest['upstreamRevision'])}",
        "    static let packs: [TinyASRPackDescriptor] = [",
    ]
    for pack in manifest["packs"]:
        languages = ", ".join(quoted(lang) for lang in pack["languages"])
        lines.append(
            f"        TinyASRPackDescriptor(id: {quoted(pack['id'])}, fileName: {quoted(pack['file'])}, "
            f"languages: [{languages}]),"
        )
    lines += ["    ]", "", "    static let defaultPackForLanguage: [String: String] = ["]
    for language, pack in manifest["defaultPackForLanguage"].items():
        lines.append(f"        {quoted(language)}: {quoted(pack)},")
    lines += ["    ]", "", "    static let automaticLanguageCodes: [String] = ["]
    codes = manifest["automaticLanguages"]
    for index in range(0, len(codes), 8):
        lines.append("        " + ", ".join(quoted(code) for code in codes[index : index + 8]) + ",")
    lines += ["    ]", "", "    static let localeIdentifiers: [String: String] = ["]
    for language, locale in manifest["localeIdentifiers"].items():
        lines.append(f"        {quoted(language)}: {quoted(locale)},")
    lines += ["    ]", "}", ""]
    OUTPUT.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote {OUTPUT} ({len(manifest['packs'])} packs)")


if __name__ == "__main__":
    main()

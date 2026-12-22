#!/usr/bin/env python3
"""Configure macOS Dock persistent items from a small JSON manifest.

Only the pinned Dock items are managed:
- persistent-apps is set to the manifest order, followed by any apps the user added
- persistent-others is set from the manifest, defaulting to []

The dynamic recent-apps section is intentionally left alone.
"""
from __future__ import annotations

import argparse
import json
import plistlib
import random
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any
from urllib.parse import quote, unquote, urlparse

REPO_ROOT = Path(__file__).resolve().parents[1]
MACOS_DEFAULT = Path("/System/Library/CoreServices/Dock.app/Contents/Resources/default.plist")
DEFAULT_CONFIG = REPO_ROOT / "macos" / "dock.json"


def run_defaults_export() -> dict[str, Any]:
    try:
        raw = subprocess.check_output(
            ["defaults", "export", "com.apple.dock", "-"], stderr=subprocess.DEVNULL
        )
    except (FileNotFoundError, subprocess.CalledProcessError):
        return {}
    try:
        data = plistlib.loads(raw)
    except Exception:
        return {}
    return data if isinstance(data, dict) else {}


def app_url(path: str) -> str:
    expanded = str(Path(path).expanduser())
    return "file://" + quote(expanded, safe="/") + ("/" if not expanded.endswith("/") else "")


def normalize_url(url: str) -> str:
    if not url:
        return ""
    return url if url.endswith("/") else url + "/"


def bundle_identifier(app_path: Path) -> str | None:
    info_plist = app_path / "Contents" / "Info.plist"
    if not info_plist.exists():
        return None
    try:
        with info_plist.open("rb") as fh:
            info = plistlib.load(fh)
        value = info.get("CFBundleIdentifier")
        return str(value) if value else None
    except Exception:
        return None


def existing_items_by_url(plist: dict[str, Any]) -> dict[str, dict[str, Any]]:
    by_url: dict[str, dict[str, Any]] = {}
    for item in plist.get("persistent-apps", []):
        if not isinstance(item, dict):
            continue
        tile_data = item.get("tile-data")
        if not isinstance(tile_data, dict):
            continue
        file_data = tile_data.get("file-data")
        if not isinstance(file_data, dict):
            continue
        url = normalize_url(str(file_data.get("_CFURLString") or ""))
        if url:
            by_url[url] = item
    return by_url


def make_tile(label: str, path: str) -> dict[str, Any]:
    app_path = Path(path).expanduser()
    tile_data: dict[str, Any] = {
        "file-data": {
            "_CFURLString": app_url(path),
            "_CFURLStringType": 15,
        },
        "file-label": label,
        "file-type": 41,
    }
    bundle_id = bundle_identifier(app_path)
    if bundle_id:
        tile_data["bundle-identifier"] = bundle_id
    return {
        "GUID": random.randint(100_000_000, 2_147_483_647),
        "tile-data": tile_data,
        "tile-type": "file-tile",
    }


def desired_items(config: dict[str, Any], current: dict[str, Any]) -> tuple[list[dict[str, Any]], list[str]]:
    existing = existing_items_by_url(current)
    items: list[dict[str, Any]] = []
    warnings: list[str] = []

    for entry in config.get("persistent_apps", []):
        if not isinstance(entry, dict):
            warnings.append(f"warn dock entry ignored (not an object): {entry!r}")
            continue
        label = str(entry.get("label") or "").strip()
        path = str(entry.get("path") or "").strip()
        if not label or not path:
            warnings.append(f"warn dock entry ignored (missing label/path): {entry!r}")
            continue

        expanded = Path(path).expanduser()
        if not expanded.exists():
            warnings.append(f"warn dock app missing, skipped: {label} ({path})")
            continue

        url = app_url(path)
        items.append(existing.get(url) or make_tile(label, path))

    return items, warnings


def current_urls(plist: dict[str, Any]) -> list[str]:
    urls: list[str] = []
    for item in plist.get("persistent-apps", []):
        try:
            urls.append(
                normalize_url(item["tile-data"]["file-data"].get("_CFURLString") or "")
            )
        except Exception:
            urls.append("")
    return urls


def added_items(current: dict[str, Any], desired_urls: list[str]) -> list[dict[str, Any]]:
    """The apps the user put in the Dock: neither in the manifest nor among those macOS starts with."""
    with MACOS_DEFAULT.open("rb") as fh:
        default = plistlib.load(fh)["persistent-apps"]
    known = {app_url(item["tile-data"]["file-data"]["_CFURLString"]) for item in default} | set(desired_urls)
    # Safari's place on disk, which macOS's own list gives by its shorter name.
    known |= {url.replace("/System/Cryptexes/", "/System/Volumes/Preboot/Cryptexes/") for url in known}
    return [
        item
        for url, item in existing_items_by_url(current).items()
        if url not in known and Path(unquote(urlparse(url).path)).exists()
    ]


def labels_from_items(items: list[dict[str, Any]]) -> list[str]:
    labels = []
    for item in items:
        tile_data = item.get("tile-data") if isinstance(item, dict) else None
        labels.append(str((tile_data or {}).get("file-label") or "<unknown>"))
    return labels


def import_plist(plist: dict[str, Any]) -> None:
    with tempfile.NamedTemporaryFile("wb", suffix=".plist", delete=False) as fh:
        tmp_path = Path(fh.name)
        plistlib.dump(plist, fh, fmt=plistlib.FMT_XML, sort_keys=False)
    try:
        subprocess.run(["defaults", "import", "com.apple.dock", str(tmp_path)], check=True)
    finally:
        tmp_path.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Configure macOS Dock pinned apps")
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument("--apply", action="store_true", help="write changes")
    parser.add_argument("--dry-run", action="store_true", help="preview only")
    parser.add_argument("--no-restart", action="store_true", help="do not restart Dock after changes")
    args = parser.parse_args()

    apply = args.apply and not args.dry_run
    config = json.loads(args.config.read_text())
    current = run_defaults_export()
    desired, warnings = desired_items(config, current)
    desired += added_items(current, current_urls({"persistent-apps": desired}))
    desired_urls = current_urls({"persistent-apps": desired})
    current_persistent_urls = current_urls(current)
    # Without persistent_others, the folders and stacks beside the Trash stay as they are.
    desired_others = config.get("persistent_others", current.get("persistent-others", []))
    if not isinstance(desired_others, list):
        print("warn dock persistent_others ignored (not a list)")
        desired_others = current.get("persistent-others", [])

    for warning in warnings:
        print(warning)
    if any("dock app missing" in warning for warning in warnings):
        # A Dock without the missing apps would be wrong; wait until they are installed.
        print("skip dock layout until every app above is installed; then rerun")
        return 0

    others_match = current.get("persistent-others", []) == desired_others
    if current_persistent_urls == desired_urls and others_match:
        print("ok   dock layout: " + ", ".join(labels_from_items(desired)))
        return 0

    print("new  dock layout: " + ", ".join(labels_from_items(desired)))
    if not apply:
        current_labels = labels_from_items(current.get("persistent-apps", []))
        print("     current: " + (", ".join(current_labels) if current_labels else "<none>"))
        return 0

    updated = dict(current)
    updated["persistent-apps"] = desired
    updated["persistent-others"] = desired_others
    import_plist(updated)
    if not args.no_restart:
        subprocess.run(["killall", "Dock"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print("done dock layout")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

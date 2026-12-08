#!/usr/bin/env python3
"""session_sheet.py — type the paper session sheet into a bundle's metadata.json (schema 3).

Usage: python3 eval/session_sheet.py <bundle_dir> --set key=value [--set …] [--ratings ratings.csv]

Known keys: age tanaka_hrmax resting_hr room_temp_c water_ml caffeine_h sleep_h warmup_w stage_w (comma list)
bout_w boom_distance_cm stop_rule notes. Anything that looks like an identity (name, email, phone, address,
netid, dob) is refused. Values are numbers when they parse, lists when comma-separated, else strings.
Rewrites checksums.sha256 and ready.json afterwards so the bundle stays importable.
"""
import argparse, hashlib, json, re, shutil, sys
from datetime import datetime, timezone
from pathlib import Path

KNOWN_KEYS = {"age", "tanaka_hrmax", "resting_hr", "room_temp_c", "water_ml", "caffeine_h", "sleep_h", "warmup_w", "stage_w", "bout_w", "boom_distance_cm", "stop_rule", "notes"}
FORBIDDEN_KEY_RE = re.compile(r"name|email|phone|address|netid|dob|birth", re.I)

def _coerce(v):
    if "," in v: return [_coerce(p.strip()) for p in v.split(",")]
    try: return int(v)
    except ValueError:
        try: return float(v)
        except ValueError: return v

def sha256_of(path: Path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()

def refresh_integrity(bundle: Path):
    names = sorted(p.name for p in bundle.iterdir() if p.is_file() and not p.name.startswith(".") and p.name not in ("ready.json", "checksums.sha256"))
    (bundle / "checksums.sha256").write_text("".join(f"{sha256_of(bundle / n)}  {n}\n" for n in names))
    files = sorted(p.name for p in bundle.iterdir() if p.is_file() and not p.name.startswith(".") and p.name != "ready.json")
    md = json.loads((bundle / "metadata.json").read_text())
    manifest = {"schema_version": "audiorate-handoff-1", "complete": True, "session_id": bundle.name,
                "audio_file": md["audio"]["file"], "completed_utc": datetime.now(timezone.utc).isoformat(),
                "files": [{"path": n, "size_bytes": (bundle / n).stat().st_size, "sha256": sha256_of(bundle / n)} for n in files]}
    tmp = bundle / ".ready.part"; tmp.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n"); tmp.replace(bundle / "ready.json")

def merge(bundle: Path, fields: dict, ratings_csv=None):
    for k in fields:
        if FORBIDDEN_KEY_RE.search(k): raise ValueError(f"refusing identity-like key: {k}")
        if k not in KNOWN_KEYS: raise ValueError(f"unknown sheet key: {k} (known: {', '.join(sorted(KNOWN_KEYS))})")
    md_path = bundle / "metadata.json"; md = json.loads(md_path.read_text())
    if md.get("schema_version", 0) < 3: raise ValueError("sheet merge needs a schema-3 bundle")
    sheet = dict(md.get("sheet") or {}); sheet.update(fields)
    if ratings_csv:
        shutil.copyfile(ratings_csv, bundle / "ratings.csv"); sheet["ratings_file"] = "ratings.csv"
    md["sheet"] = sheet
    md_path.write_text(json.dumps(md, indent=2, sort_keys=True) + "\n")
    refresh_integrity(bundle)
    return sheet

def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("bundle"); p.add_argument("--set", action="append", default=[], metavar="KEY=VALUE"); p.add_argument("--ratings")
    a = p.parse_args(argv)
    fields = {}
    for kv in a.set:
        if "=" not in kv: p.error(f"--set expects key=value, got {kv!r}")
        k, v = kv.split("=", 1); fields[k.strip()] = _coerce(v.strip())
    sheet = merge(Path(a.bundle).expanduser().resolve(), fields, Path(a.ratings) if a.ratings else None)
    print(json.dumps(sheet, indent=2, sort_keys=True)); return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

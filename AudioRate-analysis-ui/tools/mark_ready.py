#!/usr/bin/env python3
"""Mark an already-closed desktop session ready for AudioRate. Standard library only."""
import argparse
import hashlib
import json
import os
from datetime import datetime, timezone
from pathlib import Path
import re
import tempfile

LIMIT = 8 * 1024 * 1024 * 1024


def make_manifest(folder, audio, session_id):
    folder = Path(folder).resolve(strict=True)
    if not folder.is_dir():
        raise ValueError('Choose a session directory.')
    if not re.fullmatch(r'[A-Za-z0-9_.-]{1,100}', session_id):
        raise ValueError('Session ID must contain 1–100 letters, digits, underscores, dots or hyphens.')
    files = []
    snapshots = []
    total = 0
    for path in sorted(folder.rglob('*')):
        relative = path.relative_to(folder)
        if any(part.startswith('.') or part == '__MACOSX' or part.endswith('_analysis') for part in relative.parts):
            continue
        if path.is_symlink():
            raise ValueError('Symlinks are not supported: ' + relative.as_posix())
        if not path.is_file() or path.name == 'ready.json':
            continue
        if path.suffix.lower() not in ('.wav', '.m4a', '.csv', '.json') and path.name != 'checksums.sha256':
            continue
        name = relative.as_posix()
        if len(name) > 300 or any(c in name for c in ('\\', ':', '\0')):
            raise ValueError('Unsupported file path: ' + name)
        # An inbox/session directory plus at most two further directories is discoverable.
        if len(relative.parts) > 3:
            raise ValueError('Keep payloads within two directories below the session: ' + name)
        before = path.stat()
        total += before.st_size
        if total > LIMIT or len(files) >= 63:
            raise ValueError('A session must fit within 8 GiB and 63 payload files.')
        digest = hashlib.sha256()
        with path.open('rb') as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b''):
                digest.update(block)
        after = path.stat()
        if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
            raise ValueError('File changed during hashing; stop recording/transfer first: ' + name)
        snapshots.append((path, after.st_size, after.st_mtime_ns))
        files.append({'path': name, 'size_bytes': after.st_size, 'sha256': digest.hexdigest()})
    if audio not in {f['path'] for f in files} or Path(audio).suffix.lower() not in ('.wav', '.m4a'):
        raise ValueError('--audio must name an existing WAV or M4A relative to the session directory.')
    for path, size, modified in snapshots:
        current = path.stat()
        if (current.st_size, current.st_mtime_ns) != (size, modified):
            raise ValueError('A payload changed before completion. Close all files and try again.')
    result = {'schema_version': 'audiorate-handoff-1', 'complete': True,
              'session_id': session_id, 'audio_file': audio,
              'completed_utc': datetime.now(timezone.utc).isoformat(), 'files': files}
    encoded = json.dumps(result, indent=2).encode('utf-8') + b'\n'
    if total + len(encoded) > LIMIT:
        raise ValueError('The payloads and completion marker together exceed 8 GiB.')
    return encoded


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('session_folder', type=Path)
    parser.add_argument('--audio', required=True, help='Relative path, for example audio_A.wav or recording.m4a')
    parser.add_argument('--session-id', help='De-identified session code; defaults to the folder name')
    args = parser.parse_args()
    temporary = None
    try:
        folder = args.session_folder.resolve(strict=True)
        destination = folder / 'ready.json'
        if destination.exists():
            raise ValueError('ready.json already exists. Use a new directory for each finished session.')
        encoded = make_manifest(folder, args.audio, args.session_id or folder.name)
        with tempfile.NamedTemporaryFile(mode='wb', prefix='.ready-', suffix='.part', dir=folder, delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(encoded)
            stream.flush()
            os.fsync(stream.fileno())
        # Only the marker is written; recordings and metadata are never changed.
        os.replace(temporary, destination)
        temporary = None
        print('Completed-session marker saved: ' + str(destination))
    except (OSError, ValueError) as error:
        parser.exit(1, 'Could not mark session ready: ' + str(error) + '\n')
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


if __name__ == '__main__':
    main()

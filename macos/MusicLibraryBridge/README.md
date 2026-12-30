# MusicLibraryBridge

Opt-in, read-only snapshot bridge from the local macOS Music library to the shared handoff file `analysis/local/music-library.json`. It is a standalone Swift 6 package using the installed `iTunesLibrary` framework and writes only descriptive metadata. It never requests playback, audio, identifiers, downloads, or artwork unless `--export-artwork` is passed, and it makes no network requests.

## Use in the v2 import

The app passes a temporary snapshot to the [Python importer](../../analysis/README.md). For a manual build pass the standalone export with `--music-library analysis/local/music-library.json`. The resolver compares title, album, artist and media duration. The bridge supplies no catalog identifier, listening counts or saved-item links. Cloud availability alone cannot distinguish an upload from a matched or subscription track.

## Build and run

From the repository root (uses the local full Xcode toolchain; add `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if the active developer directory is Command Line Tools):

```sh
swift build -c release --package-path macos/MusicLibraryBridge
macos/MusicLibraryBridge/.build/release/music-library-bridge --export
```

Export is always explicit via `--export`. Without it (or with any other arguments) the command prints usage and exits non-zero without loading the Music library. On success stdout contains aggregate counts only, for example `Exported 1234 tracks: 210 cloud, 987 local, 37 unknown file availability.` No titles, identifiers, paths, artwork, or audio are printed or written to logs; errors go to stderr as a generic message without private details.

## Output contract

`analysis/local/music-library.json` is UTF-8 JSON with schema version `1`:

```json
{
  "schemaVersion": 1,
  "tracks": [
    {
      "title": "Example Track",
      "album": "Example Album",
      "artist": "Example Artist",
      "genre": "Pop",
      "durationMs": 180000,
      "isCloud": false,
      "hasLocalFile": true
    }
  ]
}
```

- Every track object always contains all seven keys; unavailable/uncertain values are `null`; `title` is always a string.
- `durationMs` is positive library duration in milliseconds or `null`.
- `isCloud` indicates iCloud / iTunes Match status independent of download state.
- `hasLocalFile` is `true` only for a local file location whose file exists, `false` for remote-only or missing local files, and `null` for streams/unknown locations.
- Blank/whitespace-only optional text becomes `null`. All `allMediaItems` are included; raw identifiers, paths, artwork, audio, and dates are excluded.

Output directories are created with `0700` permissions if missing. The file is written to a uniquely named temp file in the destination directory with `0600` permissions, flushed with `fsync`, then renamed atomically; failures remove the temp file.

## Tests

Tests use synthetic fixtures only. They never instantiate `ITLibrary`, open the real Music library, request permissions, or trigger downloads:

```sh
swift test --package-path macos/MusicLibraryBridge
```

Covered: explicit encoding/decoding of all fields including `null`, schema version rejection, file-availability mapping, cloud/local independence, argument parsing, atomic writer permissions/overwrite/cleanup, and artwork export/manifest merge behavior.

## Limitations

- Requires the installed `iTunesLibrary` framework and a readable local Music library for the current user; failures exit with a generic error and write nothing.
- macOS-only; reads the current user's default library and does not accept a library path.
- Cloud download status is inferred from location metadata and file existence; uncertain cases are `null`.
- The snapshot is a point-in-time copy and is not refreshed automatically.

## Artwork export (`--export-artwork`)

The bridge can export album artwork thumbnails locally and offline:

```sh
macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork
macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork --media-dir /path/to/Media.localized
```

It reads artwork from the local Music library through `ITLibrary`/`ITLibMediaItem.artwork` (with embedded file artwork as fallback) and independently scans a local media directory recursively via AVFoundation metadata. When `--media-dir` is omitted, `~/Music/Music/Media.localized` is scanned if present; an explicit missing directory is an error. Supported extensions: `m4a`, `mp3`, `flac`, `aiff`, `aif`, `wav`, `alac`, `m4b`, `mp4`, `aac`. Symlinks, zero-byte files, files over 128 MiB, and unreadable entries are skipped/counted; metadata is read only to derive hashed lookup keys.

Images are downscaled to fit 512 px, encoded as JPEG, and written under `analysis/local/artwork/images/<sha256>.jpg` with duplicate content deduplicated. `analysis/local/artwork/manifest.json` (schema version 1, atomic `0600` file beside `0700` directories) stores `entries` (`id`, `file`, `contentHash`, `source`, `sourceFormat`, `format`, `byteSize`, `width`, `height`) and hashed `index` keys (`albumArtist`, `titleArtist`, `catalogId`). Lookup keys are SHA-256 hashes of NFC-normalized, lowercased, whitespace-collapsed values with version prefix `artwork-key-v1` (`ArtworkManifest.swift`, shared with `ArtworkStore`); raw names/identifiers never appear in filenames or the manifest.

### Manifest merge and exit behavior

If a manifest already exists at `analysis/local/artwork/manifest.json`, `--export-artwork` merges deterministically: existing entries and lookup keys win on conflict; new entries are added by content-hash ID; new keys only fill missing slots. Existing images remain intact; a corrupt or unsupported existing manifest is backed up privately to `manifest.json.corrupt` (`0600`) before writing a new one.

Stdout prints aggregate counts only (`itemsQueried`, `hasArtwork`, `exported`, `imagesWritten`, `keysIndexed`, `failed`, skipped/unreadable counters, merged entries/keys, etc.). Exit 0 when the merged manifest is written (even if no artwork was found) or the `iTunesLibrary` export succeeds. If the library helper fails but a readable media directory exists, the local scan still merges and exits 0 with a generic stderr note. Exit 1 with no writes when no source is available, an explicit `--media-dir` is missing/unreadable, or an atomic write fails. Reading local media may require Music folder/Full Disk Access permissions; `ITLibrary` may require Media & Apple Music access. No network fallback is performed here; the macOS app handles optional runtime artwork fetching separately.

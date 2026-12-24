# MusicLibraryBridge

Opt-in, read-only snapshot bridge from the local macOS Music library to the shared
handoff file `analysis/local/music-library.json`. It is a standalone Swift 6
package that uses the installed `iTunesLibrary` framework and writes only
descriptive metadata. It never requests playback, artwork, audio, identifiers, or
downloads, and it makes no network requests.

## Build

From the repository root (uses the local full Xcode toolchain; add
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of each
command if the active developer directory is Command Line Tools):

```sh
swift build -c release --package-path macos/MusicLibraryBridge
```

## Run

Export is always explicit via `--export`. Run from the repository root so the
default destination resolves to `analysis/local/music-library.json`:

```sh
macos/MusicLibraryBridge/.build/release/music-library-bridge --export
```

Without `--export` (or with any other arguments) the command prints usage and
exits non-zero without loading the Music library. `--help` prints usage only.

On success, stdout contains aggregate counts only, for example:

```text
Exported 1234 tracks: 210 cloud, 987 local, 37 unknown file availability.
```

No track titles, names, identifiers, paths, artwork, or audio are printed or
written to logs. Errors go to stderr as a generic message (without underlying
error details that could contain local database paths) and exit non-zero.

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

Every track object always contains all seven keys; unavailable or uncertain
values are written as `null`. `title` is always a string.

- `durationMs`: positive library duration in milliseconds, otherwise `null`
  when zero/unavailable.
- `isCloud`: whether the item is marked as iCloud / iTunes Match, independent
  of whether it is downloaded. `null` only if unavailable.
- `hasLocalFile`: `true` only for a local file location whose file exists;
  `false` for a remote-only item or a missing local file; `null` for URL
  streams and unknown/unclassified locations.
- Blank/whitespace-only optional text fields become `null`.
- All media items reported by `allMediaItems` are included. Raw identifiers,
  file paths, artwork, audio, and dates are not part of the schema.

The output directory is created with `0700` permissions if missing. The file is
written to a uniquely named temporary file in the destination directory with
`0600` permissions, flushed with `fsync`, then renamed into place atomically. On
failure the temporary file is removed and no partial snapshot is kept.

## Tests

Tests use synthetic fixtures only. They never instantiate `ITLibrary`, open the
real Music library, request permissions, or trigger downloads:

```sh
swift test --package-path macos/MusicLibraryBridge
```

Covered: explicit JSON encoding of all fields including `null`, round-trip
decoding and schema version rejection, conservative file-availability mapping,
cloud/local independence, argument parsing, and atomic writer permissions,
overwrite behavior, and cleanup on failure.

## Limitations

- Availability depends on the installed `iTunesLibrary` framework and a readable
  local Music library for the current user. If access fails, the CLI exits with
  a generic error and writes nothing.
- The bridge is macOS-only and reads the current user's default library; it
  does not accept a library path, so tests never need or touch a real library.
- Cloud download status is inferred from location metadata and file existence;
  uncertain cases are deliberately `null` rather than guessed.
- The snapshot is a point-in-time copy and is not refreshed automatically.

## Artwork export (`--export-artwork`)

The bridge can also export album artwork thumbnails locally, offline, with an
explicit flag and an optional local media directory:

```sh
macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork
macos/MusicLibraryBridge/.build/release/music-library-bridge --export-artwork --media-dir /path/to/Media.localized
```

It reads artwork from the local Music library through `ITLibrary` /
`ITLibMediaItem.artwork` (with embedded file artwork as a per-item fallback)
and, independently, scans a local media directory recursively for embedded
artwork via AVFoundation metadata. When `--media-dir` is omitted, the default
`~/Music/Music/Media.localized` is scanned if it exists; pass an explicit
`--media-dir <path>` to scan another local media directory (a missing explicit
directory is an error). Supported audio extensions are `m4a`, `mp3`, `flac`,
`aiff`, `aif`, `wav`, `alac`, `m4b`, `mp4`, and `aac`; symlinks are skipped
(loop-safe), files over 128 MiB are skipped, zero-byte files are skipped, and
unreadable files/directories are counted and skipped gracefully. Metadata
(`commonKeyTitle`, `commonKeyArtist`, `commonKeyAlbumName`, and catalog IDs when
present) is read only to derive hashed lookup keys; no raw metadata, names, or
paths are printed or stored.

Each image is downscaled to fit 512 px on its longest side and encoded as a JPEG.
Images are named by the SHA-256 hash of the encoded bytes under
`analysis/local/artwork/images/<hash>.jpg`; duplicate content is deduplicated.
No titles, artists, albums, or paths appear in file names.

`analysis/local/artwork/manifest.json` is schema version 1, written atomically
with `0600` permissions beside `0700` directories:

```json
{
  "schemaVersion": 1,
  "source": "local-music-library",
  "entries": [
    {
      "id": "sha256-hex",
      "file": "images/sha256-hex.jpg",
      "contentHash": "sha256-hex",
      "source": "embedded-media-file",
      "sourceFormat": "png",
      "format": "jpeg",
      "byteSize": 12345,
      "width": 512,
      "height": 512
    }
  ],
  "index": {
    "albumArtist": { "<hash-of-normalized-album-artist>": "sha256-hex" },
    "titleArtist": { "<hash-of-normalized-title-artist>": "sha256-hex" },
    "catalogId": {}
  }
}
```

Lookup keys are SHA-256 hashes of NFC-normalized, lowercased, whitespace-collapsed
values with version prefix `artwork-key-v1` (see `ArtworkManifest.swift`), shared
with `ArtworkStore` and `analysis/artwork_fallback.py`. Raw names and identifiers
are never stored in the manifest. The manifest stays in the ignored/private local
tree and is never committed.

### Manifest merge

If a manifest already exists at `analysis/local/artwork/manifest.json` (for
example from an earlier `iTunesLibrary` export), `--export-artwork` merges into
it deterministically: existing entries and existing lookup keys are preserved
and win on conflict; new entries are added by content-hash ID; new keys only
fill missing lookup keys. Existing image files are left intact and only new
images are written. If the existing manifest is missing, a new one is created.
If it is corrupt or has an unsupported schema version, its bytes are backed up
privately to `manifest.json.corrupt` (`0600`) and the new manifest is written.

Stdout prints aggregate counts only, for example:

```text
Artwork export: itemsQueried=... hasArtwork=... exported=... imagesWritten=... keysIndexed=... failed=... skippedWithoutMetadata=... mediaScanned=... filesScanned=... withArtwork=... unsupportedFiles=... symlinksSkipped=... skippedZeroByte=... skippedTooLarge=... skippedNoArtwork=... unreadableFiles=... permissionErrors=... mergedEntries=... mergedKeys=... existingEntriesKept=... existingManifestCorrupt=....
```

### Exit semantics, permissions, and limitations

- Success (exit 0) when the local media directory was scanned and the merged
  manifest was written (even if no artwork was found), or when the
  `iTunesLibrary` export succeeds.
- If the `iTunesLibrary` helper fails (`NSCocoaErrorDomain 4097` on some
  machines) but the default or explicit local media directory is readable, the
  local embedded-artwork scan still runs, merges into the manifest, prints the
  aggregate counts, and exits 0 with a generic stderr note.
- Exit 1 with a generic message and no writes when no source is available
  (library unavailable and no local media directory), when an explicit
  `--media-dir` is missing/not a directory, when the local media directory is
  unreadable, or when an atomic write fails.
- Reading local media files assumes the process can read the user's Music folder;
  Full Disk Access or normal Music folder permissions may be required.
- `ITLibrary(apiVersion:)` may require the Music app helper and Media & Apple
  Music access under System Settings > Privacy & Security.
- No network fallback is performed here; see `analysis/artwork_fallback.py` for
  the separate opt-in fallback.

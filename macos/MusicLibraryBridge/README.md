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

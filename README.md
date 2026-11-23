# Yotox

For moving the project to another computer, see [local state and setup notes](docs/local-state.md).

- [ ] can we reuse audio accross accounts?
- [ ] can we reuse icons accross accounts?
- [ ] build card dump import (mommabear audio)
- [ ] build audible importer
- [x] build libro.fm importer
- [X] look in to how the app adds card to the library (resolve?)

## Split an audiobook into real chapters

```bash
mix yotox.chapterize_book "$HOME/Downloads/The Wild Robot.m4b" \
  --output-dir "$HOME/Downloads/Wild Robot chapterized" \
  --expected-chapters 80
```

Finds pauses, confirms spoken chapter announcements with local Parakeet, and
writes separate M4B files without re-encoding. Reruns reuse completed work.
Requires FFmpeg and the existing `parakeet-mlx` environment; no Yoto login needed.
See [chapterization usage](docs/chapterize.md) for review files and options.

## Libro.fm -> Yoto importer

Import an owned audiobook by its Libro.fm audiobook ISBN (hyphens are allowed):

```bash
mix yotox.libro_to_yoto --isbn 9781234567890
```

Look up the library audiobook ID without downloading or uploading anything
(optional; imports only need the ISBN):

```bash
mix yotox.libro_book_id 9781234567890
```

ISBN lookup reads all library pages and matches the ISBN directly. Downloads use
`/api/v10/audiobooks/<isbn>/packaged_m4b`, falling back to the MP3 manifest at
`/api/v9/download-manifest?isbn=<isbn>` when no M4B package is available. No receipt
lookup or title/author matching is involved. The former `--purchase-id` option and
`yotox.libro_purchase_id` command have been removed.

Combine multiple owned books into **one** Yoto playlist, in the supplied ISBN order:

```bash
mix yotox.combine_books 9781234567890 9781234567891 --title "My Collection"
# Equivalent:
mix yotox.libro_to_yoto --isbns 9781234567890,9781234567891 --title "My Collection"
```

Each book's tracks keep their normal order, including chapter splitting for a
single M4B with VTT chapters. Track titles are prefixed with the book title.
The first book supplies the cover unless you pass `--cover-image`. Without
`--title`, book titles are joined with ` + `. Chapter icon ranges refer to the
combined track list. Each book has its own download/split directory. All ISBNs
must resolve before downloads start, and all books are prepared before uploads.
Use the audiobook ISBN from Libro.fm, rather than a print edition's ISBN.
Combined imports discover VTT files separately for each book; `--vtt-path` is
available only for single-book imports.

Import from already-downloaded local files:

```bash
mix yotox.libro_to_yoto --source-dir /path/to/libro-download --title "My Playlist"
```

Uploads/transcodes run with three tracks in flight by default, preserving playlist
order even when tracks finish out of order. Set `--upload-concurrency 1` for serial
uploads or choose another value from 1–8. Icons are prepared serially before audio
uploads. HTTP retries use Req's default handling for transient failures and rate
limits, including `Retry-After` when supplied. Playlist creation waits for every
track to succeed.

Clean chapter and track titles on an existing MYO playlist without uploading audio:

```bash
mix yotox.retitle CARD_ID --dry-run
mix yotox.retitle CARD_ID
```

Use the card ID printed by the importer. The preview shows each title change;
running without `--dry-run` saves it to the same playlist. Artwork, audio references,
track order, and playback settings are retained.

Older imports incorrectly labeled every track as AAC, even when Yoto transcoded
the upload to Opus. If the actual codec has been verified as Opus, repair the
existing playlist without re-uploading:

```bash
mix yotox.set_format CARD_ID opus --dry-run
mix yotox.set_format CARD_ID opus
```

This sets the format metadata for every uploaded audio track. It does not convert
audio; only use it when all tracks have the specified codec. New imports retain
the format returned by Yoto's transcoder automatically.

## Pixel chapter icons

Add icons while importing, selecting an inclusive range of sorted audio files:

```bash
mix yotox.libro_to_yoto --source-dir /path/to/audio --title "My Book" \
  --cover-image /path/to/cover.png \
  --first-chapter-track 3 --last-chapter-track 47
```

This numbers files 3–47 as `CHAP 1`–`CHAP 45`. Files outside the range keep
default icons. Both range options are required; icons are enabled automatically.
Positions refer to the final sorted files after any M4B splitting. An invalid
range fails before any cover, icon, or audio uploads.

Alternatively, pass `--chapter-icons` to choose numbers from `Chapter N` titles.
Without either option, importing keeps the default icons.

Generate transparent 16×16 PNGs with `CHAP` above a larger number:

```bash
mix yotox.icons --count 44 --output icons/green-ember
```

No login or uploads are needed to generate files. Use `--from 41 --count 4`
for a smaller range. Numbers 1–999 are supported; existing matching files
in the output directory are replaced.
Each chapter uses a color from a curated 12-color palette, cycling through teal,
blue, violet, pink, coral, gold, and green tones. The label is slightly dimmer than
the number. Colors are determined by chapter number and remain consistent across runs.
Uploaded chapter icon IDs are remembered in the ignored `.yoto_icon_cache.json`
file. Imports and playlist edits reuse those IDs across runs without uploading
the same generated image again. The cache is tied to the login session and exact
PNG bytes, so token refreshes retain it, while signing in again or changing the
artwork triggers another upload. Yoto also deduplicates identical uploads.
Deleting the cache safely forces uploads again, for example if icons were
removed from your Yoto account. No credentials are stored in this cache.

Apply generated icons directly to an existing playlist:

```bash
mix yotox.chapter_icons CARD_ID --dry-run
mix yotox.chapter_icons CARD_ID
```

Or select an inclusive range by position, ignoring titles:

```bash
mix yotox.chapter_icons CARD_ID --first-chapter-track 3 --last-chapter-track 47 --dry-run
mix yotox.chapter_icons CARD_ID --first-chapter-track 3 --last-chapter-track 47
```

This assigns `CHAP 1` through `CHAP 45` to playlist entries 3–47 and leaves
all surrounding entries alone. Positions start at 1 and correspond to the
one-file-per-chapter entries created by our importer. Range mode requires one
track per selected chapter. Both range options are required together.

Without range options, this reads the number from each `Chapter N` title, including titles like
`chapter 1_Heather...`; intro, prologue, and other unnumbered entries keep
their existing icons. It replaces icons on the matching chapters and all
tracks underneath them, preserving audio references, titles, and other settings.
The dry run performs no uploads or writes. Applying uploads each distinct
number once, then saves the same playlist using the official icon/content APIs.

## Yoto API setup

Yotox uses the official [Yoto Developer API](https://yoto.dev/llms.txt).
Authentication follows Yoto's [CLI OAuth + PKCE guide](https://yoto.dev/authentication/headless-cli-auth/).

1. Create a **Public Client** in the [Yoto developer dashboard](https://dashboard.yoto.dev/).
2. Register `http://127.0.0.1:54387/callback` as an allowed redirect URL.
3. Set your public client ID in `config/config.exs`:

```elixir
config :yotox, :yoto_client_id, "your-public-client-id"
```

Then sign in:

```bash
mix yotox.login
```

Open the URL printed in your terminal, sign in on Yoto's website, and return to
the terminal. The login listens only on `127.0.0.1` and times out after five minutes.
For another port, register its callback URL and pass
`mix yotox.login --redirect-uri http://127.0.0.1:8788/callback`.

`config/runtime.exs` reads `System.get_env("YOTO_CLIENT_ID")` to override the configured client ID at startup,
so you can use `export YOTO_CLIENT_ID="another-client-id"` when needed.
No client secret or Yoto
password is needed. The requested scopes are `user:content:manage user:content:view offline_access`,
which cover reading and managing MYO content, audio, covers, icons, and refresh tokens.
If you signed in before the read scope was added, run `mix yotox.login` again before
retitling an existing playlist. Refreshing a token does not grant new scopes. Tokens are saved
locally in the ignored `.auth_info` file with owner-only permissions and refreshed
automatically, including during long imports. Rotated refresh tokens replace the
old tokens atomically.

Existing tokens from the old borrowed client cannot be reused: run
`mix yotox.login` once to replace them. The old file is replaced only after a
successful login. Yoto username/password login is no longer supported.

The importer keeps Yoto's default chapter/track icons unless `--chapter-icons`
or the chapter range options are supplied. Use `yotox.chapter_icons` after
importing to add or replace numbered icons on an existing playlist.
Playlist creation and audio/cover uploads use documented endpoints.
`Yotox.API.get_myo_content(auth)` lists your MYO playlists, and
`Yotox.API.get_card(auth, card_id)` reads owned/shared MYO content with playable URLs.

### Features without a documented replacement

The current published API reference does not list the private endpoints previously
used for family library listing, adding/removing library cards, or browsing the
Club catalog. Those API methods now raise an explicit error without calling the
private API. Consequently, library-wide CSV/SQL exports, library-wide backups,
and Club availability exports are unavailable. Individual MYO backups remain
available through `Yotox.dump_card/3`; this does not provide access to purchased
Yoto card content. `--add-to-library` fails before preparing or uploading anything;
manage your library in the Yoto app instead.

Optional Libro.fm credentials (if `.libro_auth_info` is not present):

```bash
export LIBRO_FM_USERNAME="you@example.com"
export LIBRO_FM_PASSWORD="..."
```

Run the offline test suite without starting the databases, web server, or workers:

```bash
mix test --no-start
```

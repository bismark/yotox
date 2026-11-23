# Local state and setup

Git preserves application code, Mix tasks, Python and AppleScript utilities,
database migrations, cover templates, documentation, and the existing tests.
Media, databases, credentials, generated exports, and personal API snapshots
remain local and are excluded by the repository's `.gitignore`.

## Moving the code

Commits are local. Copy the repository including `.git`, or create a Git bundle
outside the checkout and clone it on the destination computer:

```bash
# On the source computer, choose an existing destination directory.
git bundle create /path/to/transfer/yotox.bundle --all
git bundle verify /path/to/transfer/yotox.bundle

# On the destination computer:
git clone /path/to/transfer/yotox.bundle yotox
```

A bundle contains committed Git history and refs. It does not contain ignored
files, untracked files, uncommitted changes, or machine-local Git configuration.
Set your local Git identity again on the destination computer.

## Files to transfer separately

- `downloads/`, `dumps/`, and `dumps_backup/`: source media and existing backups.
- `data/`: chapterization reports, review audio, cached work, and scripture icons.
- `the_wild_robot_parakeet_complete/` and `the_wild_robot_parakeet_split/`:
  processed audio and chapter confirmation metadata.
- `club_cards.sqlite3`, `library_cards.sqlite3`, and `libro_prices.sqlite3`:
  database state and price history. Use SQLite's backup API or `.backup` command
  to create consistent copies. Copying only a live database file can omit recent
  changes held in its `-wal` file. Keep original databases and sidecars until the
  restored copies have been checked. The older `.backup` file may be stale.
- `.env`, `.auth_info`, and `.libro_auth_info`: credentials and login state.
  Transfer privately, or configure credentials and sign in again.
- `.yoto_icon_cache.json`: optional cache of uploaded icon IDs.
- `covers/`, generated PDFs/HTML/CSVs/ZIPs, and loose audio files: retain any
  outputs you want. `club_cards.csv` was previously tracked; its current copy
  remains on disk but is now ignored. Older copies remain in Git history.
- `brainbot.json`, `nemo.json`, `up.json`, `on_sale.json`, and
  `priv/bom-upload.json`: personal snapshots and account-specific upload state.
- `chapters.txt`, `derp.txt`, and `.agent/`: local reference material and notes.

Rebuild `deps/`, `_build/`, `.elixir_ls/`, and Python caches on the new machine.
Some batch-import artwork lives outside this checkout under `~/Downloads`;
copy that separately if you intend to rerun those imports.

## Runtime requirements and known portability issues

- `mix.exs` requires Elixir `~> 1.17`; the preservation pass compiled with
  Elixir 1.19.5 on OTP 28. `mix.lock` records Mix dependency versions.
- Install dependencies with `mix deps.get`, then compile with `mix compile`.
- Audio inspection, splitting, and cover conversion require `ffmpeg` and
  `ffprobe` on `PATH`.
- Chapterization requires Python 3 and a separate `parakeet-mlx` environment
  with Mac GPU support. Python/Parakeet versions are not yet pinned. See
  [chapterization](chapterize.md) for interpreter and model-cache options.
- `.env.example` lists environment variables without credentials. The application
  does not automatically load `.env`; export required values in the shell.
- For new databases, run `mix ecto.create` and `mix ecto.migrate` for the three
  configured repositories. For transferred databases, back them up before
  applying any pending migrations.
- `mix yotox.libro_to_yoto` starts the full application, including the web server
  on port 4000 and Oban background jobs. Inspect pending jobs and scheduled
  scraping/deployment before running a second copy with restored databases.
- Cover printing currently calls Chromium at
  `/Applications/Chromium.app/Contents/MacOS/Chromium`.
- `scripts/green_ember_remaining.sh` contains source and artwork paths specific
  to the original computer; review these before running it.
- `tap_web_container.py` needs macOS Safari Web Apps and `audiotee`.
  The two `ytmusic*.scpt` files are separate experiments targeting a local
  Cocomelon Radio app; `ytmusic copy.scpt` is a compiled AppleScript.
- `rename.py` and `rename.python` are historical directory-renaming scripts.
  They execute immediately when run or imported; inspect their paths first.
- Scripture helpers expect `priv/bofm-icons/` and `priv/bofm-icons.json`, while
  the existing local assets are in `data/`. That mismatch remains unresolved.

## Preservation checks

No new unit tests were written. The existing suites can run without starting
the application or its background jobs:

```bash
mix test --no-start
python3 -m unittest discover -s test -p '*_test.py'
```

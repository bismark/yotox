# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```bash
# Install dependencies
mix deps.get

# Start Phoenix server with IEx
iex -S mix phx.server

# Format code
mix format

# Database migrations
mix ecto.migrate -r Yotox.LibroRepo
mix ecto.migrate -r Yotox.ClubRepo
mix ecto.migrate -r Yotox.LibraryRepo
```

Key IEx commands:
```elixir
# Libro.fm scraping
Yotox.LibroFM.Scraper.start_scrape()                  # Async scrape via Oban workers
Yotox.LibroFM.BookFetcher.fetch_and_store(9780008519919)  # Fetch single book by ISBN

# Check Oban job queue
Oban.Job |> Yotox.LibroRepo.all()

# Yoto API
Yotox.API.login()  # Browser OAuth; requires YOTO_CLIENT_ID
Yotox.API.get_myo_content(auth_info)
# Library-wide dumps and Club exports have no documented API replacement.
```

## Architecture

**Three SQLite databases** managed via separate Ecto repos:
- `LibroRepo` (libro_prices.sqlite3) - Audiobook price tracking with `Audiobook` schema
- `ClubRepo` (club_cards.sqlite3) - Yoto club card availability
- `LibraryRepo` (library_cards.sqlite3) - Personal Yoto library cards

**Audiobook schema** stores all price data directly:
- Current: `sale_price`, `retail_price`, `on_sale`, `price_updated_at`
- Historical: `lowest_price`, `lowest_price_at`, `last_sale_price`, `last_sale_at`

**Libro.fm modules** (`Yotox.LibroFM.*`):
- `Api` - All API calls (authenticated and public)
  - `fetch_audiobook_details/2` - Book metadata
  - `fetch_prices/1` - Scrapes schema.org pricing
- `BookFetcher` - Shared logic for fetching and storing
  - `fetch_and_store/1` - Fetches book + pricing, stores to DB
  - `update_price/4` - Updates price fields on existing audiobook
- `Scraper` - Orchestrates scraping via `start_scrape/1`
- `Formatter` - CSV and HTML export

**Libro.fm workers** (`Yotox.LibroFM.Workers.*`):
1. `FetchGenrePageWorker` - Fetches paginated genre listings, enqueues book workers
2. `FetchBookWorker` - Fetches individual audiobook details and pricing
3. `CheckOffSaleWorker` - Finds stale books after scrape, enqueues verification jobs
4. `VerifyBookPriceWorker` - Re-fetches pricing for stale books to confirm off-sale status

Workers enqueue follow-up workers with delays (2s spacing) for rate limiting.

**Web interface** at `localhost:4000`:
- `YotoxWeb.AudiobooksController` - Static HTML with embedded JSON data
- Vanilla JS for client-side search, filtering, sorting
- Simple query - all price data is on the audiobooks table

## Key Patterns

- Price fields update only when values change; lowest_price tracks all-time low
- Books can be ignored with reason: `manual` (user toggle) or `not_found` (scrape failure)
- Auth tokens persisted to `.auth_info` and `.libro_auth_info` JSON files

## Ecto Migrations

- Always prefer Ecto DSL for schema changes and for data operations (e.g. repo().insert_all)

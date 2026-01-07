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
Yotox.API.login(username, password)
Yotox.dump_library(auth_info)
```

## Architecture

**Three SQLite databases** managed via separate Ecto repos:
- `LibroRepo` (libro_prices.sqlite3) - Audiobook price tracking with `Audiobook` and `PriceObservation` schemas
- `ClubRepo` (club_cards.sqlite3) - Yoto club card availability
- `LibraryRepo` (library_cards.sqlite3) - Personal Yoto library cards

**Libro.fm modules** (`Yotox.LibroFM.*`):
- `Api` - All API calls (authenticated and public)
  - `fetch_audiobook_details/2` - Book metadata
  - `fetch_prices/1` - Scrapes schema.org pricing
- `BookFetcher` - Shared logic for fetching and storing
  - `fetch_and_store/1` - Fetches book + pricing, stores to DB
  - `upsert_audiobook/1` - Insert or update audiobook
  - `record_price_if_changed/5` - Deduplicates price observations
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
- Vanilla JS for client-side search, filtering, sorting (no LiveView/Tabulator)
- Uses subqueries to efficiently get latest/lowest prices in single query

## Key Patterns

- Price observations only inserted when price changes (deduplication)
- Books can be ignored with reason: `manual` (user toggle) or `not_found` (scrape failure)
- Auth tokens persisted to `.auth_info` and `.libro_auth_info` JSON files

## Ecto Migrations

- Always prefer Ecto DSL for schema changes and for data operations (e.g. repo().insert_all)

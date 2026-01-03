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
Yotox.LibroFMScraper.start_scrape()              # Async scrape via Oban workers
Yotox.LibroFMScraper.fetch_book(9780008519919)   # Fetch single book by ISBN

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

**Oban workers** for rate-limited scraping pipeline:
1. `FetchGenrePageWorker` - Fetches paginated genre listings, enqueues book workers
2. `FetchBookWorker` - Fetches individual audiobook details and pricing
3. `CheckOffSaleWorker` - Records off-sale transitions after scrape completes

Workers enqueue follow-up workers with delays (2s spacing) for rate limiting.

**Price extraction** from Libro.fm:
- API call to `/api/v10/explore/audiobook_details/{isbn}` for metadata
- HTML scrape for schema.org JSON-LD pricing data
- `extract_prices/1` in `LibroFMScraper` handles the Purchase offer vs subscription price logic

**Web interface** at `localhost:4000`:
- `YotoxWeb.AudiobooksLive` - LiveView dashboard with search, filters, sorting
- Uses subqueries to efficiently get latest/lowest prices in single query

## Key Patterns

- Price observations only inserted when price changes (deduplication)
- Books can be ignored with reason: `manual` (user toggle) or `not_found` (scrape failure)
- Auth tokens persisted to `.auth_info` and `.libro_auth_info` JSON files

## Ecto Migrations

- Always prefer Ecto DSL for schema changes and for data operations (e.g. repo().insert_all)

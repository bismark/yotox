defmodule Yotox.LibroFM.Scraper do
  @moduledoc """
  Orchestrates scraping of on-sale audiobooks from Libro.fm.
  For single book fetching, use `Yotox.LibroFM.BookFetcher.fetch_and_store/1`.
  """

  alias Yotox.LibroFM.Workers.FetchGenrePageWorker

  @genre_id 3

  @doc """
  Starts an async scrape using Oban workers.
  Jobs are rate-limited and will run in the background.

  Options:
    - `:genre_id` - genre to scrape (default: 3 for Children's)
  """
  @spec start_scrape(keyword()) :: :ok
  def start_scrape(opts \\ []) do
    genre_id = Keyword.get(opts, :genre_id, @genre_id)
    scrape_started_at = DateTime.utc_now() |> DateTime.to_iso8601()

    %{page: 1, genre_id: genre_id, scrape_started_at: scrape_started_at}
    |> FetchGenrePageWorker.new()
    |> Oban.insert!()

    IO.puts("Scrape started! Jobs will run in the background.")
    IO.puts("Monitor with: Oban.Job |> Yotox.LibroRepo.all()")
    :ok
  end
end

defmodule Yotox.LibroFM.Workers.FetchGenrePageWorker do
  @moduledoc """
  Fetches a single page of the Libro.fm genre listing.
  Enqueues FetchBookWorker jobs for each ISBN found.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.Api
  alias Yotox.LibroFM.Workers.FetchBookWorker
  alias Yotox.LibroFM.Workers.CheckOffSaleWorker

  @seconds_between_books 2

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"page" => page, "genre_id" => genre_id, "scrape_started_at" => scrape_started_at}
      }) do
    IO.puts("[FetchGenrePageWorker] Fetching page #{page} of genre #{genre_id}...")

    response = Api.fetch_genre_page(genre_id, page: page, on_sale: true)
    %{"audiobook_collection" => collection} = response

    %{"audiobooks" => audiobooks, "page" => current_page, "total_pages" => total_pages} =
      collection

    isbns = Enum.map(audiobooks, & &1["isbn"])

    IO.puts(
      "[FetchGenrePageWorker] Page #{current_page}/#{total_pages}, found #{length(isbns)} books"
    )

    # Enqueue book fetch jobs, spread out over time
    isbns
    |> Enum.with_index()
    |> Enum.each(fn {isbn, idx} ->
      %{isbn: isbn, scrape_started_at: scrape_started_at}
      |> FetchBookWorker.new(schedule_in: idx * @seconds_between_books)
      |> Oban.insert!()
    end)

    # Enqueue next page if there are more
    if current_page < total_pages do
      delay = length(isbns) * @seconds_between_books + 2

      %{page: current_page + 1, genre_id: genre_id, scrape_started_at: scrape_started_at}
      |> __MODULE__.new(schedule_in: delay)
      |> Oban.insert!()

      IO.puts("[FetchGenrePageWorker] Scheduled page #{current_page + 1} in #{delay}s")
    else
      # Last page - enqueue job to check for books that went off sale
      delay = length(isbns) * @seconds_between_books + 5

      %{scrape_started_at: scrape_started_at}
      |> CheckOffSaleWorker.new(schedule_in: delay)
      |> Oban.insert!()

      IO.puts(
        "[FetchGenrePageWorker] All pages fetched! CheckOffSaleWorker scheduled in #{delay}s"
      )
    end

    :ok
  end
end

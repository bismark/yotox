defmodule Yotox.LibroFM.Workers.CheckOffSaleWorker do
  @moduledoc """
  Finds books that weren't seen in the current scrape and enqueues
  VerifyBookPriceWorker jobs to check if they went off sale.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.LibroFM.Workers.VerifyBookPriceWorker

  @seconds_between_books 2

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scrape_started_at" => scrape_started_at_str}}) do
    {:ok, scrape_started_at, _} = DateTime.from_iso8601(scrape_started_at_str)

    IO.puts("[CheckOffSaleWorker] Finding books that weren't updated in this scrape...")

    # Find books not updated in this scrape
    stale_isbns =
      from(a in Audiobook,
        where: a.last_fetched_at < ^scrape_started_at and a.ignored == false,
        select: a.isbn
      )
      |> LibroRepo.all()

    IO.puts(
      "[CheckOffSaleWorker] Found #{length(stale_isbns)} stale books, enqueueing verification jobs"
    )

    # Enqueue verification jobs, spread out over time
    stale_isbns
    |> Enum.with_index()
    |> Enum.each(fn {isbn, idx} ->
      %{isbn: isbn}
      |> VerifyBookPriceWorker.new(schedule_in: idx * @seconds_between_books)
      |> Oban.insert!()
    end)

    IO.puts("[CheckOffSaleWorker] Enqueued #{length(stale_isbns)} verification jobs")

    :ok
  end
end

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
  alias Yotox.LibroFM.Workers.DeployWorker

  @seconds_between_books 2
  @stale_if_not_fetched_within_hours 12

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scrape_started_at" => _scrape_started_at_str}}) do
    cutoff = DateTime.utc_now() |> DateTime.add(-@stale_if_not_fetched_within_hours, :hour)

    IO.puts(
      "[CheckOffSaleWorker] Finding on-sale books not fetched in last #{@stale_if_not_fetched_within_hours} hours..."
    )

    # Find on-sale books not fetched recently (same window as FetchGenrePageWorker skip logic)
    stale_isbns =
      from(a in Audiobook,
        where:
          a.last_fetched_at < ^cutoff and
            a.ignored == false and
            a.on_sale == true,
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

    # Schedule deploy after all verification jobs should be complete
    # Add buffer for job execution time
    deploy_delay = length(stale_isbns) * @seconds_between_books + 30

    %{}
    |> DeployWorker.new(schedule_in: deploy_delay)
    |> Oban.insert!()

    IO.puts("[CheckOffSaleWorker] Deploy scheduled in #{deploy_delay}s")

    :ok
  end
end

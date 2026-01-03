defmodule Yotox.Workers.CheckOffSaleWorker do
  @moduledoc """
  Checks for books that were previously on sale but weren't seen in the current scrape.
  Records a price observation with on_sale: false for each.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"scrape_started_at" => scrape_started_at_str}}) do
    {:ok, scrape_started_at, _} = DateTime.from_iso8601(scrape_started_at_str)

    IO.puts("[CheckOffSaleWorker] Checking for books that went off sale...")

    # Find books not updated in this scrape
    stale_isbns =
      from(a in Audiobook,
        where: a.last_fetched_at < ^scrape_started_at,
        select: a.isbn
      )
      |> LibroRepo.all()

    # For each, check if their last observation was on_sale: true
    off_sale_count =
      stale_isbns
      |> Enum.count(fn isbn ->
        mark_off_sale_if_needed(isbn, scrape_started_at)
      end)

    IO.puts("[CheckOffSaleWorker] Marked #{off_sale_count} books as off sale")

    :ok
  end

  defp mark_off_sale_if_needed(isbn, now) do
    latest = Audiobook.latest_price(isbn)

    # Only mark off sale if we have valid price data
    if latest && latest.on_sale && latest.sale_price do
      # Insert a new observation marking it as off sale
      %PriceObservation{}
      |> PriceObservation.changeset(%{
        isbn: isbn,
        sale_price: latest.sale_price,
        retail_price: latest.retail_price,
        on_sale: false,
        observed_at: DateTime.truncate(now, :second)
      })
      |> LibroRepo.insert!()

      IO.puts("[CheckOffSaleWorker] #{isbn} -> Marked off sale")
      true
    else
      false
    end
  end
end

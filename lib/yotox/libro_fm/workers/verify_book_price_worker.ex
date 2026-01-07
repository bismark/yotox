defmodule Yotox.LibroFM.Workers.VerifyBookPriceWorker do
  @moduledoc """
  Oban worker that verifies pricing for a book that wasn't seen in the latest scrape.
  Records a price observation if the status changed.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.BookFetcher
  alias Yotox.LibroFM.Api
  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"isbn" => isbn}}) do
    isbn = if is_binary(isbn), do: String.to_integer(isbn), else: isbn
    latest = Audiobook.latest_price(isbn)

    # Skip if no previous price or already off sale
    if is_nil(latest) or not latest.on_sale do
      IO.puts("[VerifyBookPriceWorker] #{isbn} -> Skipping (no price or already off sale)")
      :ok
    else
      IO.puts("[VerifyBookPriceWorker] #{isbn} -> Verifying current price...")

      {sale_price, retail_price, is_on_sale} = Api.fetch_prices(isbn)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # Update audiobook last_fetched_at
      case LibroRepo.get(Audiobook, isbn) do
        nil -> :ok
        audiobook -> BookFetcher.upsert_audiobook(%{isbn: audiobook.isbn, last_fetched_at: now})
      end

      # Record price if changed
      case BookFetcher.record_price_if_changed(isbn, sale_price, retail_price, is_on_sale, now) do
        :inserted ->
          status = if is_on_sale, do: "still on sale", else: "OFF SALE"
          IO.puts("[VerifyBookPriceWorker] #{isbn} -> #{status} @ $#{sale_price}")

        _ ->
          IO.puts("[VerifyBookPriceWorker] #{isbn} -> unchanged")
      end

      :ok
    end
  end
end

defmodule Yotox.LibroFM.Workers.VerifyBookPriceWorker do
  @moduledoc """
  Oban worker that verifies pricing for a book that wasn't seen in the latest scrape.
  Updates price fields if the status changed.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroFM.Api
  alias Yotox.LibroFM.BookFetcher
  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"isbn" => isbn}}) do
    isbn = if is_binary(isbn), do: String.to_integer(isbn), else: isbn
    audiobook = LibroRepo.get(Audiobook, isbn)

    # Skip if no audiobook or already off sale
    if is_nil(audiobook) or not audiobook.on_sale do
      IO.puts("[VerifyBookPriceWorker] #{isbn} -> Skipping (not found or already off sale)")
      :ok
    else
      {sale_price, retail_price, is_on_sale} = Api.fetch_prices(isbn)

      case BookFetcher.update_price(audiobook, sale_price, retail_price, is_on_sale) do
        {:ok, :price_changed} ->
          status = if is_on_sale, do: "PRICE CHANGED (still on sale)", else: "OFF SALE"
          IO.puts("[VerifyBookPriceWorker] #{isbn} -> #{status} @ $#{sale_price}")

        {:ok, :price_same} ->
          IO.puts("[VerifyBookPriceWorker] #{isbn} -> still on sale @ $#{sale_price}")

        :skip ->
          IO.puts("[VerifyBookPriceWorker] #{isbn} -> skipped (no price data)")
      end

      :ok
    end
  end
end

defmodule Yotox.LibroFM.BookFetcher do
  @moduledoc """
  Core logic for fetching and storing audiobook data from Libro.fm.
  Used by both the sync scraper and async Oban workers.
  """

  alias Yotox.LibroFM.Api
  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation

  @type fetch_result :: :ok | {:error, String.t()}

  @doc """
  Fetches audiobook details and pricing, then stores to database.
  Returns :ok on success, {:error, reason} on failure.
  """
  @spec fetch_and_store(integer()) :: fetch_result()
  def fetch_and_store(isbn) when is_integer(isbn) do
    details = Api.fetch_audiobook_details(isbn)
    audiobook_data = get_in(details, ["data", "audiobook"])

    if is_nil(audiobook_data) do
      mark_not_found(isbn)
      {:error, "book not found"}
    else
      {sale_price, retail_price, is_on_sale} = Api.fetch_prices(isbn)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      audiobook_attrs = %{
        isbn: isbn,
        title: audiobook_data["title"],
        subtitle: audiobook_data["subtitle"],
        author: Enum.join(audiobook_data["authors"] || [], ", "),
        language: get_in(audiobook_data, ["audiobook_info", "audio_language_display"]),
        series_name: audiobook_data["series"],
        series_num: to_string_or_nil(audiobook_data["series_num"]),
        description: audiobook_data["description"],
        link: "https://libro.fm/audiobooks/#{isbn}",
        duration_seconds: get_in(audiobook_data, ["audiobook_info", "duration"]),
        last_fetched_at: now
      }

      audiobook = upsert_audiobook(audiobook_attrs)
      record_price_if_changed(audiobook.isbn, sale_price, retail_price, is_on_sale, now)

      :ok
    end
  end

  @doc """
  Upserts an audiobook record.
  """
  @spec upsert_audiobook(map()) :: Audiobook.t()
  def upsert_audiobook(attrs) do
    case LibroRepo.get(Audiobook, attrs.isbn) do
      nil ->
        %Audiobook{}
        |> Audiobook.changeset(attrs)
        |> LibroRepo.insert!()

      existing ->
        existing
        |> Audiobook.changeset(attrs)
        |> LibroRepo.update!()
    end
  end

  @doc """
  Marks a book as not found/ignored.
  """
  @spec mark_not_found(integer()) :: Audiobook.t()
  def mark_not_found(isbn) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case LibroRepo.get(Audiobook, isbn) do
      nil ->
        %Audiobook{}
        |> Audiobook.changeset(%{
          isbn: isbn,
          title: "[Not Found]",
          ignored: true,
          ignore_reason: "not_found",
          last_fetched_at: now
        })
        |> LibroRepo.insert!()

      existing ->
        existing
        |> Audiobook.changeset(%{
          ignored: true,
          ignore_reason: "not_found",
          last_fetched_at: now
        })
        |> LibroRepo.update!()
    end
  end

  @doc """
  Records a price observation if the price or status changed.
  Returns :ok, :skip, or :inserted.
  """
  @spec record_price_if_changed(
          integer(),
          Decimal.t() | nil,
          Decimal.t() | nil,
          boolean(),
          DateTime.t()
        ) :: :ok | :skip | :inserted
  def record_price_if_changed(_isbn, nil, _retail_price, _is_on_sale, _now), do: :skip

  def record_price_if_changed(isbn, sale_price, retail_price, is_on_sale, now) do
    latest = Audiobook.latest_price(isbn)

    should_insert =
      is_nil(latest) or
        latest.on_sale != is_on_sale or
        not Decimal.eq?(latest.sale_price || Decimal.new(0), sale_price) or
        not Decimal.eq?(latest.retail_price || Decimal.new(0), retail_price || Decimal.new(0))

    if should_insert do
      %PriceObservation{}
      |> PriceObservation.changeset(%{
        isbn: isbn,
        sale_price: sale_price,
        retail_price: retail_price,
        on_sale: is_on_sale,
        observed_at: now
      })
      |> LibroRepo.insert!()

      :inserted
    else
      :ok
    end
  end

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(val), do: to_string(val)
end

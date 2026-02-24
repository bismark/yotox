defmodule Yotox.LibroFM.BookFetcher do
  @moduledoc """
  Core logic for fetching and storing audiobook data from Libro.fm.
  Used by both the sync scraper and async Oban workers.
  """

  alias Yotox.LibroFM.Api
  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook

  @type fetch_result :: {:ok, atom()} | {:error, String.t()}

  @doc """
  Fetches audiobook details and pricing, then stores to database.
  Returns {:ok, status} on success where status is :new, :price_changed, or :price_same.
  Returns {:error, reason} on failure.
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

      status =
        upsert_audiobook_with_price(audiobook_attrs, sale_price, retail_price, is_on_sale, now)

      {:ok, status}
    end
  end

  @doc """
  Updates price fields for an existing audiobook.
  Used by VerifyBookPriceWorker to check if books went off-sale.
  Returns {:ok, status} or :skip.
  """
  def update_price(_audiobook, nil, _retail_price, _is_on_sale), do: :skip
  def update_price(_audiobook, _sale_price, nil, _is_on_sale), do: :skip

  def update_price(audiobook, sale_price, retail_price, is_on_sale) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {price_attrs, status} =
      build_price_attrs(audiobook, sale_price, retail_price, is_on_sale, now)

    # Always update last_fetched_at when we verify price
    price_attrs = Map.put(price_attrs, :last_fetched_at, now)

    audiobook
    |> Audiobook.changeset(price_attrs)
    |> LibroRepo.update!()

    {:ok, status}
  end

  defp upsert_audiobook_with_price(attrs, nil, _retail_price, _is_on_sale, _now) do
    upsert_audiobook(attrs)
    :no_price
  end

  defp upsert_audiobook_with_price(attrs, _sale_price, nil, _is_on_sale, _now) do
    upsert_audiobook(attrs)
    :no_price
  end

  defp upsert_audiobook_with_price(attrs, sale_price, retail_price, is_on_sale, now) do
    existing = LibroRepo.get(Audiobook, attrs.isbn)
    {price_attrs, status} = build_price_attrs(existing, sale_price, retail_price, is_on_sale, now)
    full_attrs = Map.merge(attrs, price_attrs)

    case existing do
      nil ->
        %Audiobook{}
        |> Audiobook.changeset(full_attrs)
        |> LibroRepo.insert!()

      audiobook ->
        audiobook
        |> Audiobook.changeset(full_attrs)
        |> LibroRepo.update!()
    end

    status
  end

  defp build_price_attrs(existing, sale_price, retail_price, is_on_sale, now) do
    is_new = is_nil(existing)

    price_changed? =
      is_new or
        not Decimal.equal?(sale_price, existing.sale_price || Decimal.new(0)) or
        not Decimal.equal?(retail_price, existing.retail_price || Decimal.new(0)) or
        is_on_sale != existing.on_sale

    status =
      cond do
        is_new -> :new
        price_changed? -> :price_changed
        true -> :price_same
      end

    base_attrs = %{
      sale_price: sale_price,
      retail_price: retail_price,
      on_sale: is_on_sale
    }

    base_attrs =
      if price_changed? do
        Map.put(base_attrs, :price_updated_at, now)
      else
        base_attrs
      end

    # Update lowest price if this is the new low
    lowest_attrs =
      if is_nil(existing) or is_nil(existing.lowest_price) or
           Decimal.lt?(sale_price, existing.lowest_price) do
        %{lowest_price: sale_price, lowest_price_at: now}
      else
        %{}
      end

    # Update last_sale if going off-sale (and was on sale)
    last_sale_attrs =
      if not is_on_sale and (is_nil(existing) or existing.on_sale == true) do
        # Use the current sale price as the last sale price
        price = if existing && existing.sale_price, do: existing.sale_price, else: sale_price
        %{last_sale_price: price, last_sale_at: now}
      else
        %{}
      end

    attrs =
      base_attrs
      |> Map.merge(lowest_attrs)
      |> Map.merge(last_sale_attrs)

    {attrs, status}
  end

  defp upsert_audiobook(attrs) do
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

  defp mark_not_found(isbn) do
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

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(val), do: to_string(val)
end

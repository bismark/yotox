defmodule Yotox.Workers.FetchBookWorker do
  @moduledoc """
  Fetches details for a single audiobook and stores to database.
  """

  use Oban.Worker, queue: :libro, max_attempts: 3

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation

  @base_url "https://libro.fm"
  @user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"isbn" => isbn} = _args}) do
    # Ensure isbn is an integer (Oban args go through JSON)
    isbn = if is_binary(isbn), do: String.to_integer(isbn), else: isbn
    IO.puts("[FetchBookWorker] Fetching #{isbn}...")

    # Fetch API details
    details = fetch_audiobook_details(isbn)
    audiobook_data = get_in(details, ["data", "audiobook"])

    if is_nil(audiobook_data) do
      IO.puts("[FetchBookWorker] #{isbn} -> Book not found, marking as ignored")
      mark_not_found(isbn)
      :ok
    else
      # Fetch schema.org for pricing
      schema_org = fetch_schema_org(isbn)
      schema_data = Enum.find(schema_org, %{}, &(&1["@type"] == "Audiobook"))
      {sale_price, retail_price, is_on_sale} = Yotox.LibroFMScraper.extract_prices(schema_data)

      # Prepare audiobook attributes (use job isbn, not API response)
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
        link: schema_data["url"] || "https://libro.fm/audiobooks/#{isbn}",
        duration_seconds: get_in(audiobook_data, ["audiobook_info", "duration"]),
        last_fetched_at: now
      }

      # Upsert audiobook
      audiobook = upsert_audiobook(audiobook_attrs)

      # Record price observation if changed
      maybe_insert_price_observation(audiobook.isbn, sale_price, retail_price, is_on_sale, now)

      :ok
    end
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
        # Create a minimal record for tracking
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

  defp maybe_insert_price_observation(isbn, sale_price, retail_price, is_on_sale, now) do
    # Don't insert if we couldn't extract valid prices
    if is_nil(sale_price) do
      IO.puts("[FetchBookWorker] #{isbn} -> No price data extracted, skipping observation")
      :skip
    else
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

        status = if is_on_sale, do: "ON SALE", else: "not on sale"
        IO.puts("[FetchBookWorker] #{isbn} -> New price: $#{sale_price} (#{status})")
      else
        IO.puts("[FetchBookWorker] #{isbn} -> Price unchanged")
      end
    end
  end

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(val), do: to_string(val)

  defp fetch_audiobook_details(isbn) do
    url = "#{@base_url}/api/v10/explore/audiobook_details/#{isbn}"
    Req.get!(url).body
  end

  defp fetch_schema_org(isbn) do
    url = "#{@base_url}/audiobooks/#{isbn}"
    headers = [{"user-agent", @user_agent}]
    html = Req.get!(url, headers: headers, compressed: true).body

    html
    |> Floki.parse_document!()
    |> Floki.find("script[type=\"application/ld+json\"]")
    |> Enum.map(fn script ->
      script
      |> Floki.text(js: true)
      |> Jason.decode!()
    end)
  end
end

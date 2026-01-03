defmodule Yotox.LibroFMScraper do
  @moduledoc """
  Scrapes on-sale children's audiobooks from Libro.fm (unauthenticated).
  Stores data in SQLite database with price history tracking.
  """

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation
  alias Yotox.Workers.FetchGenrePageWorker

  @base_url "https://libro.fm"
  @genre_id 3
  @delay_ms 400
  @user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15"

  @doc """
  Fetches a single audiobook by ISBN (synchronous).

  Example:
      Yotox.LibroFMScraper.fetch_book(9780008519919)
  """
  def fetch_book(isbn) when is_integer(isbn) do
    IO.puts("Fetching #{isbn}...")

    case process_book(isbn) do
      :ok -> IO.puts("Done!")
      {:error, reason} -> IO.puts("Error: #{reason}")
    end
  end

  def fetch_book(isbn) when is_binary(isbn) do
    fetch_book(String.to_integer(isbn))
  end

  @doc """
  Starts an async scrape using Oban workers.
  Jobs are rate-limited and will run in the background.

  Options:
    - `:genre_id` - genre to scrape (default: 3 for Children's)
  """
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

  @doc """
  Scrapes all on-sale children's audiobooks synchronously (legacy).
  Fetches API details and schema.org data for each book.

  Options:
    - `:dry_run` - if true, only fetches first page (default: false)
    - `:refresh_hours` - skip books fetched within this many hours (default: nil, always fetch)
  """
  def scrape_childrens_on_sale(opts \\ []) do
    dry_run = Keyword.get(opts, :dry_run, false)
    refresh_hours = Keyword.get(opts, :refresh_hours)

    isbns = fetch_all_isbns(dry_run)
    IO.puts("Found #{length(isbns)} on-sale children's audiobooks#{if dry_run, do: " (dry run)", else: ""}")

    # Filter out recently fetched books if refresh_hours is set
    isbns_to_fetch = filter_recent(isbns, refresh_hours)

    if length(isbns_to_fetch) < length(isbns) do
      IO.puts("Skipping #{length(isbns) - length(isbns_to_fetch)} recently fetched books")
    end

    isbns_to_fetch
    |> Enum.with_index(1)
    |> Enum.each(fn {isbn, idx} ->
      IO.puts("[#{idx}/#{length(isbns_to_fetch)}] Processing #{isbn}")
      process_book(isbn)
    end)

    IO.puts("Done! Processed #{length(isbns_to_fetch)} books.")
  end

  @doc """
  One-off import of existing JSON files into the database.
  Reads from downloads/libro_fm_sale/{isbn}/details.json and schema_org.json.
  """
  def import_from_json(dir \\ "downloads/libro_fm_sale") do
    dirs =
      dir
      |> File.ls!()
      |> Enum.reject(&(&1 in [".", "..", ".DS_Store"]))

    IO.puts("Found #{length(dirs)} books to import")

    imported =
      dirs
      |> Enum.with_index(1)
      |> Enum.count(fn {isbn_dir, idx} ->
        IO.puts("[#{idx}/#{length(dirs)}] Importing #{isbn_dir}")
        import_book_from_json(dir, isbn_dir)
      end)

    IO.puts("Done! Imported #{imported} books.")
  end

  defp import_book_from_json(base_dir, isbn_dir) do
    details_path = Path.join([base_dir, isbn_dir, "details.json"])
    schema_path = Path.join([base_dir, isbn_dir, "schema_org.json"])

    with {:ok, details_raw} <- File.read(details_path),
         {:ok, schema_raw} <- File.read(schema_path),
         {:ok, details} <- Jason.decode(details_raw),
         {:ok, schema} <- Jason.decode(schema_raw) do
      audiobook_data = get_in(details, ["data", "audiobook"])
      schema_data = Enum.find(schema, %{}, &(&1["@type"] == "Audiobook"))
      offers = schema_data["offers"] || %{}

      # Use a fixed timestamp for the historical import
      observed_at = ~U[2025-12-04 00:00:00Z]

      audiobook_attrs = %{
        isbn: audiobook_data["isbn"],
        title: audiobook_data["title"],
        subtitle: audiobook_data["subtitle"],
        author: Enum.join(audiobook_data["authors"] || [], ", "),
        language: get_in(audiobook_data, ["audiobook_info", "audio_language_display"]),
        series_name: audiobook_data["series"],
        series_num: to_string_or_nil(audiobook_data["series_num"]),
        description: audiobook_data["description"],
        link: schema_data["url"] || "https://libro.fm/audiobooks/#{isbn_dir}",
        duration_seconds: get_in(audiobook_data, ["audiobook_info", "duration"]),
        last_fetched_at: observed_at
      }

      audiobook = upsert_audiobook(audiobook_attrs)

      sale_price = parse_price(offers["lowPrice"])
      retail_price = parse_price(offers["highPrice"])

      # Always insert for historical import (no dedup check)
      %PriceObservation{}
      |> PriceObservation.changeset(%{
        isbn: audiobook.isbn,
        sale_price: sale_price,
        retail_price: retail_price,
        on_sale: true,
        observed_at: observed_at
      })
      |> LibroRepo.insert!()

      IO.puts("  -> Imported: #{audiobook_attrs.title} @ $#{sale_price}")
      true
    else
      error ->
        IO.puts("  -> Skipping #{isbn_dir}: #{inspect(error)}")
        false
    end
  end

  defp filter_recent(isbns, nil), do: isbns
  defp filter_recent(isbns, refresh_hours) do
    cutoff = DateTime.utc_now() |> DateTime.add(-refresh_hours * 3600, :second)

    recently_fetched =
      from(a in Audiobook,
        where: a.isbn in ^isbns and a.last_fetched_at >= ^cutoff,
        select: a.isbn
      )
      |> LibroRepo.all()
      |> MapSet.new()

    Enum.reject(isbns, &MapSet.member?(recently_fetched, &1))
  end

  defp fetch_all_isbns(dry_run) do
    fetch_all_isbns(1, [], dry_run)
  end

  defp fetch_all_isbns(page, acc, dry_run) do
    IO.puts("Fetching genre page #{page}...")
    delay()

    response = fetch_genre_page(page)
    %{"audiobook_collection" => collection} = response
    %{"audiobooks" => audiobooks, "page" => current_page, "total_pages" => total_pages} = collection

    isbns = Enum.map(audiobooks, & &1["isbn"])
    all_isbns = acc ++ isbns

    IO.puts("  Page #{current_page}/#{total_pages}, found #{length(isbns)} books")

    if current_page >= total_pages or dry_run do
      all_isbns
    else
      fetch_all_isbns(page + 1, all_isbns, dry_run)
    end
  end

  defp fetch_genre_page(page) do
    url = "#{@base_url}/api/v10/explore/genres/#{@genre_id}"
    params = [on_sale: "true", page: page]

    Req.get!(url, params: params).body
  end

  defp process_book(isbn) do
    # Fetch API details
    delay()
    details = fetch_audiobook_details(isbn)
    audiobook_data = get_in(details, ["data", "audiobook"])

    if is_nil(audiobook_data) do
      mark_not_found(isbn)
      {:error, "book not found (marked as ignored)"}
    else
      # Fetch schema.org for pricing
      delay()
      schema_org = fetch_schema_org(isbn)
      schema_data = Enum.find(schema_org, %{}, &(&1["@type"] == "Audiobook"))
      {sale_price, retail_price, is_on_sale} = extract_prices(schema_data)

      # Prepare audiobook attributes
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      audiobook_attrs = %{
        isbn: audiobook_data["isbn"],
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

  @doc """
  Extracts purchase price and retail price from schema.org data.
  Returns {sale_price, retail_price, is_on_sale}.

  Pricing logic:
  - First tries to get price from workExample.potentialAction.expectsAcceptanceOf[category=Purchase]
  - Falls back to offers.lowPrice if no Purchase offer found
  - Compares to offers.highPrice to determine if on sale
  """
  def extract_prices(schema_data) do
    offers = schema_data["offers"] || %{}
    retail_price = parse_price(offers["highPrice"])

    # Find the Purchase offer in workExample.potentialAction.expectsAcceptanceOf
    purchase_offer =
      schema_data
      |> get_in(["workExample", "potentialAction", "expectsAcceptanceOf"])
      |> List.wrap()
      |> Enum.find(&(&1["category"] == "Purchase"))

    # Use Purchase offer price, or fall back to lowPrice
    purchase_price =
      case parse_price(purchase_offer && purchase_offer["price"]) do
        nil -> parse_price(offers["lowPrice"])
        price -> price
      end

    # It's on sale if purchase price is less than retail price
    is_on_sale =
      purchase_price != nil and retail_price != nil and
        Decimal.lt?(purchase_price, retail_price)

    {purchase_price, retail_price, is_on_sale}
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

  defp maybe_insert_price_observation(isbn, sale_price, retail_price, is_on_sale, now) do
    # Don't insert if we couldn't extract valid prices
    if is_nil(sale_price) do
      IO.puts("  -> No price data extracted, skipping observation")
      :skip
    else
      latest = Audiobook.latest_price(isbn)

      # Only insert if price or on_sale status changed, or this is the first observation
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
        IO.puts("  -> New price recorded: $#{sale_price} (#{status})")
      else
        IO.puts("  -> Price unchanged")
      end
    end
  end

  defp parse_price(nil), do: nil
  defp parse_price(price) when is_binary(price), do: Decimal.new(price)
  defp parse_price(price) when is_number(price), do: Decimal.from_float(price)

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

  defp delay do
    Process.sleep(@delay_ms)
  end
end

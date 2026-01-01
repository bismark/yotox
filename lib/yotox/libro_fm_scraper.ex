defmodule Yotox.LibroFMScraper do
  @moduledoc """
  Scrapes on-sale children's audiobooks from Libro.fm (unauthenticated).
  Stores data in SQLite database with price history tracking.
  """

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation

  @base_url "https://libro.fm"
  @genre_id 3
  @delay_ms 400
  @user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15"

  @doc """
  Scrapes all on-sale children's audiobooks.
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

    # Fetch schema.org for pricing
    delay()
    schema_org = fetch_schema_org(isbn)
    schema_data = List.first(schema_org) || %{}
    offers = schema_data["offers"] || %{}

    # Prepare audiobook attributes
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    audiobook_attrs = %{
      isbn: audiobook_data["isbn"],
      title: audiobook_data["title"],
      author: Enum.join(audiobook_data["authors"] || [], ", "),
      language: get_in(audiobook_data, ["audiobook_info", "audio_language_display"]),
      series_name: audiobook_data["series"],
      series_num: audiobook_data["series_num"],
      description: audiobook_data["description"],
      link: schema_data["url"] || "https://libro.fm/audiobooks/#{isbn}",
      duration_seconds: get_in(audiobook_data, ["audiobook_info", "duration"]),
      last_fetched_at: now
    }

    # Upsert audiobook
    audiobook = upsert_audiobook(audiobook_attrs)

    # Record price observation if changed
    sale_price = parse_price(offers["lowPrice"])
    retail_price = parse_price(offers["highPrice"])

    maybe_insert_price_observation(audiobook.isbn, sale_price, retail_price, now)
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

  defp maybe_insert_price_observation(isbn, sale_price, retail_price, now) do
    latest = Audiobook.latest_price(isbn)

    # Only insert if price changed or this is the first observation
    should_insert =
      is_nil(latest) or
        not Decimal.eq?(latest.sale_price || Decimal.new(0), sale_price || Decimal.new(0)) or
        not Decimal.eq?(latest.retail_price || Decimal.new(0), retail_price || Decimal.new(0))

    if should_insert do
      %PriceObservation{}
      |> PriceObservation.changeset(%{
        isbn: isbn,
        sale_price: sale_price,
        retail_price: retail_price,
        on_sale: true,
        observed_at: now
      })
      |> LibroRepo.insert!()

      IO.puts("  -> New price recorded: $#{sale_price}")
    else
      IO.puts("  -> Price unchanged")
    end
  end

  defp parse_price(nil), do: nil
  defp parse_price(price) when is_binary(price), do: Decimal.new(price)
  defp parse_price(price) when is_number(price), do: Decimal.from_float(price)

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

defmodule Yotox.LibroFM.Api do
  @moduledoc """
  Centralized module for all Libro.fm API interactions.
  """

  @base_url "https://libro.fm"
  @user_agent "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15"

  @type auth_info :: %{
          access_token: String.t(),
          created_at: DateTime.t()
        }

  @type isbn :: integer() | String.t()

  # =============================================================================
  # Authenticated API calls
  # =============================================================================

  @spec login(String.t(), String.t()) :: auth_info()
  def login(username, password) do
    url = @base_url <> "/oauth/token"

    body = %{
      grant_type: "password",
      username: username,
      password: password
    }

    res = Req.post!(url, json: body)
    %{"access_token" => access_token, "created_at" => created_at} = res.body

    %{
      access_token: access_token,
      created_at: DateTime.from_unix!(created_at)
    }
  end

  @spec get_library(auth_info()) :: map()
  def get_library(auth_info) do
    url = @base_url <> "/api/v10/library"
    headers = auth_headers(auth_info)

    Req.get!(url, headers: headers).body
  end

  @spec metadata_by_isbn(auth_info(), isbn()) :: map()
  def metadata_by_isbn(auth_info, isbn) do
    url = @base_url <> "/api/v10/users/metadata/by_isbn/#{isbn}"
    headers = auth_headers(auth_info)

    Req.get!(url, headers: headers).body
  end

  @spec purchases(auth_info()) :: map()
  def purchases(auth_info) do
    url = @base_url <> "/api/v10/users/purchases"
    headers = auth_headers(auth_info)

    Req.get!(url, headers: headers).body
  end

  @spec purchase_info(auth_info(), String.t() | integer()) :: map()
  def purchase_info(auth_info, purchase_id) do
    url = @base_url <> "/api/v10/users/purchases/#{purchase_id}"
    headers = auth_headers(auth_info)

    Req.get!(url, headers: headers).body
  end

  defp auth_headers(auth_info) do
    [{"authorization", "Bearer #{auth_info.access_token}"}]
  end

  # =============================================================================
  # Public API calls (auth optional)
  # =============================================================================

  @doc """
  Fetches audiobook details from the explore API.
  Returns the full API response body.

  Options:
    - :auth - optional auth_info for authenticated requests
  """
  @spec fetch_audiobook_details(isbn(), keyword()) :: map()
  def fetch_audiobook_details(isbn, opts \\ []) do
    url = "#{@base_url}/api/v10/explore/audiobook_details/#{isbn}"
    headers = maybe_auth_headers(opts[:auth])

    Req.get!(url, headers: headers).body
  end

  @doc """
  Fetches a page of audiobooks from a genre.

  Options:
    - :on_sale - filter to on-sale books (default: true)
    - :page - page number (default: 1)
    - :auth - optional auth_info for authenticated requests
  """
  @spec fetch_genre_page(integer(), keyword()) :: map()
  def fetch_genre_page(genre_id, opts \\ []) do
    url = "#{@base_url}/api/v10/explore/genres/#{genre_id}"
    headers = maybe_auth_headers(opts[:auth])

    params =
      [
        on_sale: Keyword.get(opts, :on_sale, true),
        page: Keyword.get(opts, :page, 1)
      ]
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    Req.get!(url, headers: headers, params: params).body
  end

  @doc """
  Fetches current pricing for an audiobook by scraping schema.org data.

  Returns `{sale_price, retail_price, is_on_sale}` where prices are Decimals.
  """
  @spec fetch_prices(isbn()) :: {Decimal.t() | nil, Decimal.t() | nil, boolean()}
  def fetch_prices(isbn) do
    url = "#{@base_url}/audiobooks/#{isbn}"
    headers = [{"user-agent", @user_agent}]
    html = Req.get!(url, headers: headers, compressed: true).body

    schema_data =
      html
      |> Floki.parse_document!()
      |> Floki.find("script[type=\"application/ld+json\"]")
      |> Enum.map(fn script ->
        script
        |> Floki.text(js: true)
        |> Jason.decode!()
      end)
      |> Enum.find(%{}, &(&1["@type"] == "Audiobook"))

    extract_prices(schema_data)
  end

  defp maybe_auth_headers(nil), do: []
  defp maybe_auth_headers(auth_info), do: auth_headers(auth_info)

  defp extract_prices(schema_data) do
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

  @doc """
  Parses a price value into a Decimal.
  Handles nil, strings, and numbers.
  """
  @spec parse_price(nil | String.t() | number()) :: Decimal.t() | nil
  def parse_price(nil), do: nil
  def parse_price(price) when is_binary(price), do: Decimal.new(price)
  def parse_price(price) when is_number(price), do: Decimal.from_float(price)
end

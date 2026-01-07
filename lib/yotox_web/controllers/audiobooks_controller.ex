defmodule YotoxWeb.AudiobooksController do
  use Phoenix.Controller, formats: [:html]

  plug :put_layout, html: {YotoxWeb.Layouts, :root}
  plug :put_view, html: YotoxWeb.AudiobooksHTML

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook
  alias Yotox.Schemas.PriceObservation

  def index(conn, _params) do
    {audiobooks, languages} = get_audiobook_data()

    render(conn, :index,
      audiobooks_json: Jason.encode!(audiobooks),
      languages: languages,
      count: length(audiobooks)
    )
  end

  @doc """
  Returns {audiobooks_list, languages_list} for rendering.
  Excludes ignored books.
  """
  def get_audiobook_data do
    # Subquery for max observed_at per ISBN (to find latest with valid price)
    max_observed_subquery =
      from(p in PriceObservation,
        where: not is_nil(p.sale_price),
        group_by: p.isbn,
        select: %{isbn: p.isbn, max_observed_at: max(p.observed_at)}
      )

    # Subquery for latest price observation (join back to get full row)
    latest_subquery =
      from(p in PriceObservation,
        join: m in subquery(max_observed_subquery),
        on: p.isbn == m.isbn and p.observed_at == m.max_observed_at,
        select: %{
          isbn: p.isbn,
          sale_price: p.sale_price,
          retail_price: p.retail_price,
          on_sale: p.on_sale
        }
      )

    # Subquery for lowest price per ISBN (excluding nulls)
    lowest_subquery =
      from(p in PriceObservation,
        where: not is_nil(p.sale_price),
        group_by: p.isbn,
        select: %{isbn: p.isbn, lowest_price: min(p.sale_price)}
      )

    query =
      from(a in Audiobook,
        left_join: latest in subquery(latest_subquery),
        on: latest.isbn == a.isbn,
        left_join: lowest in subquery(lowest_subquery),
        on: lowest.isbn == a.isbn,
        where: a.ignored == false,
        select: %{
          isbn: a.isbn,
          title: a.title,
          subtitle: a.subtitle,
          author: a.author,
          language: a.language,
          series_name: a.series_name,
          series_num: a.series_num,
          link: a.link,
          duration_seconds: a.duration_seconds,
          last_fetched_at: a.last_fetched_at,
          sale_price: latest.sale_price,
          retail_price: latest.retail_price,
          on_sale: latest.on_sale,
          lowest_price: lowest.lowest_price
        }
      )

    audiobooks =
      query
      |> LibroRepo.all()
      |> Enum.map(fn row ->
        hours_per_dollar =
          if row.duration_seconds && row.sale_price do
            sale_price_float = Decimal.to_float(row.sale_price)

            if sale_price_float > 0 do
              hours = row.duration_seconds / 3600
              Float.round(hours / sale_price_float, 2)
            end
          end

        %{
          isbn: row.isbn,
          title: row.title,
          subtitle: row.subtitle,
          authors: parse_authors(row.author),
          language: row.language,
          series_name: row.series_name,
          series_num: row.series_num,
          link: row.link,
          duration_seconds: row.duration_seconds,
          last_fetched_at: row.last_fetched_at && DateTime.to_iso8601(row.last_fetched_at),
          sale_price: row.sale_price && Decimal.to_float(row.sale_price),
          retail_price: row.retail_price && Decimal.to_float(row.retail_price),
          lowest_price: row.lowest_price && Decimal.to_float(row.lowest_price),
          on_sale: row.on_sale,
          hours_per_dollar: hours_per_dollar
        }
      end)

    languages =
      from(a in Audiobook,
        select: a.language,
        distinct: true,
        where: not is_nil(a.language) and a.ignored == false
      )
      |> LibroRepo.all()
      |> Enum.sort()

    {audiobooks, languages}
  end

  defp parse_authors(nil), do: []
  defp parse_authors(""), do: []

  defp parse_authors(author_string) do
    author_string
    |> String.split(", ")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end
end

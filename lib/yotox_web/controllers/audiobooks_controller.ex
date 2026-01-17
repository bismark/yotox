defmodule YotoxWeb.AudiobooksController do
  use Phoenix.Controller, formats: [:html]

  plug :put_layout, html: {YotoxWeb.Layouts, :root}
  plug :put_view, html: YotoxWeb.AudiobooksHTML

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook

  def index(conn, _params) do
    {audiobooks, languages} = get_audiobook_data()

    render(conn, :index,
      audiobooks_json: Jason.encode!(audiobooks),
      languages: languages,
      count: length(audiobooks),
      deployed_at: DateTime.utc_now() |> Calendar.strftime("%b %-d, %Y")
    )
  end

  @doc """
  Returns {audiobooks_list, languages_list} for rendering.
  Excludes ignored books.
  """
  def get_audiobook_data do
    audiobooks =
      from(a in Audiobook, where: a.ignored == false)
      |> LibroRepo.all()
      |> Enum.map(fn a ->
        hours_per_dollar =
          if a.duration_seconds && a.sale_price do
            sale_price_float = Decimal.to_float(a.sale_price)

            if sale_price_float > 0 do
              hours = a.duration_seconds / 3600
              Float.round(hours / sale_price_float, 2)
            end
          end

        %{
          isbn: a.isbn,
          title: a.title,
          subtitle: a.subtitle,
          authors: parse_authors(a.author),
          language: a.language,
          series_name: a.series_name,
          series_num: a.series_num,
          link: a.link,
          duration_seconds: a.duration_seconds,
          price_updated_at: a.price_updated_at && DateTime.to_iso8601(a.price_updated_at),
          last_fetched_at: a.last_fetched_at && DateTime.to_iso8601(a.last_fetched_at),
          sale_price: a.sale_price && Decimal.to_float(a.sale_price),
          retail_price: a.retail_price && Decimal.to_float(a.retail_price),
          lowest_price: a.lowest_price && Decimal.to_float(a.lowest_price),
          lowest_price_at: a.lowest_price_at && DateTime.to_iso8601(a.lowest_price_at),
          last_sale_price: a.last_sale_price && Decimal.to_float(a.last_sale_price),
          last_sale_at: a.last_sale_at && DateTime.to_iso8601(a.last_sale_at),
          on_sale: a.on_sale,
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

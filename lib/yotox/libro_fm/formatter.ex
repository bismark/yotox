defmodule Yotox.LibroFM.Formatter do
  @moduledoc """
  Formats Libro.fm audiobook data from the database into CSV or static HTML.
  """

  import Ecto.Query

  alias Yotox.LibroRepo
  alias Yotox.Schemas.Audiobook

  @output_file "libro_fm_sale.csv"
  @html_output_file "audiobooks.html"

  @headers [
    "ISBN",
    "Title",
    "Author",
    "Language",
    "Sale Price",
    "Member Price",
    "Retail Price",
    "Savings",
    "Lowest Ever",
    "Last On Sale",
    "Series Name",
    "Series Number",
    "Libro.fm Link",
    "Audio Length",
    "Hours per Dollar",
    "Description"
  ]

  def export_csv(opts \\ []) do
    output_file = Keyword.get(opts, :output, @output_file)

    rows =
      from(a in Audiobook, order_by: a.title)
      |> LibroRepo.all()
      |> Enum.map(&load_book_data/1)
      |> Enum.sort_by(& &1.sale_price)

    csv =
      [@headers | Enum.map(rows, &to_row/1)]
      |> CSV.encode()
      |> Enum.join()

    File.write!(output_file, csv)
    IO.puts("Exported #{length(rows)} books to #{output_file}")
  end

  @doc """
  Exports audiobooks to a standalone HTML file.
  Uses the same template as the web controller.
  """
  def export_html(opts \\ []) do
    output_file = Keyword.get(opts, :output, @html_output_file)

    {audiobooks, languages} = YotoxWeb.AudiobooksController.get_audiobook_data()

    assigns = %{
      audiobooks_json: Jason.encode!(audiobooks),
      languages: languages,
      count: length(audiobooks),
      inner_content: nil
    }

    # Render the template
    inner_content =
      YotoxWeb.AudiobooksHTML.index(assigns)
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()

    # Render the layout with inner_content
    html =
      YotoxWeb.Layouts.root(%{inner_content: {:safe, inner_content}})
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()

    File.write!(output_file, html)
    IO.puts("Exported #{length(audiobooks)} books to #{output_file}")
  end

  defp load_book_data(audiobook) do
    latest = Audiobook.latest_price(audiobook.isbn)
    lowest = Audiobook.lowest_price(audiobook.isbn)
    last_on_sale = Audiobook.last_on_sale(audiobook.isbn)

    sale_price = decimal_to_float(latest && latest.sale_price)
    retail_price = decimal_to_float(latest && latest.retail_price)

    %{
      isbn: audiobook.isbn,
      title: audiobook.title,
      author: audiobook.author || "",
      language: audiobook.language || "",
      sale_price: sale_price,
      member_price: member_price(sale_price),
      retail_price: retail_price,
      savings: savings(retail_price, sale_price),
      lowest_ever: decimal_to_float(lowest),
      last_on_sale: format_date(last_on_sale && last_on_sale.observed_at),
      series_name: audiobook.series_name,
      series_num: audiobook.series_num,
      link: audiobook.link || "",
      duration: format_duration(audiobook.duration_seconds),
      hours_per_dollar: hours_per_dollar(audiobook.duration_seconds, sale_price),
      description: strip_html(audiobook.description || "")
    }
  end

  defp decimal_to_float(nil), do: nil
  defp decimal_to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp decimal_to_float(other), do: other

  defp format_duration(nil), do: ""

  defp format_duration(seconds) when is_integer(seconds) do
    hours = div(seconds, 3600)
    minutes = div(rem(seconds, 3600), 60)

    "#{String.pad_leading(Integer.to_string(hours), 3, "0")}:#{String.pad_leading(Integer.to_string(minutes), 2, "0")}"
  end

  defp format_date(nil), do: ""
  defp format_date(%DateTime{} = dt), do: Calendar.strftime(dt, "%Y-%m-%d")

  defp member_price(nil), do: nil
  defp member_price(sale_price), do: Float.round(sale_price * 0.7, 2)

  defp savings(nil, _), do: nil
  defp savings(_, nil), do: nil
  defp savings(retail, sale), do: Float.round(retail - sale, 2)

  defp hours_per_dollar(nil, _), do: nil
  defp hours_per_dollar(_, nil), do: nil
  defp hours_per_dollar(_, price) when price == 0.0, do: nil

  defp hours_per_dollar(seconds, price) do
    hours = seconds / 3600
    Float.round(hours / price, 2)
  end

  defp to_row(book) do
    [
      book.isbn,
      book.title,
      book.author,
      book.language,
      format_price(book.sale_price),
      format_price(book.member_price),
      format_price(book.retail_price),
      format_price(book.savings),
      format_price(book.lowest_ever),
      book.last_on_sale,
      book.series_name || "",
      book.series_num || "",
      book.link,
      book.duration,
      format_number(book.hours_per_dollar),
      book.description
    ]
  end

  defp format_price(nil), do: ""
  defp format_price(price), do: "$#{:erlang.float_to_binary(price, decimals: 2)}"

  defp format_number(nil), do: ""
  defp format_number(num), do: :erlang.float_to_binary(num, decimals: 2)

  defp strip_html(text) do
    text
    |> Floki.parse_fragment!()
    |> Floki.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end
end

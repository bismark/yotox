defmodule Yotox.LibroFMFormatter do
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
  Exports audiobooks to a standalone HTML file with embedded Tabulator.
  """
  def export_html(opts \\ []) do
    output_file = Keyword.get(opts, :output, @html_output_file)

    {audiobooks, languages} = YotoxWeb.AudiobooksController.get_audiobook_data()
    audiobooks_json = Jason.encode!(audiobooks)
    languages_json = Jason.encode!(languages)
    count = length(audiobooks)
    generated_at = DateTime.utc_now() |> DateTime.to_iso8601()

    html = build_static_html(audiobooks_json, languages_json, count, generated_at)

    File.write!(output_file, html)
    IO.puts("Exported #{count} books to #{output_file}")
  end

  defp build_static_html(audiobooks_json, languages_json, count, generated_at) do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Libro.fm Price Tracker</title>
        <link href="https://unpkg.com/tabulator-tables@6.3.1/dist/css/tabulator.min.css" rel="stylesheet">
        <script src="https://unpkg.com/tabulator-tables@6.3.1/dist/js/tabulator.min.js"></script>
        <style>
          * { box-sizing: border-box; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
            margin: 0;
            padding: 20px;
            background: #f5f5f5;
          }
          h1 { margin: 0 0 20px 0; }
          .stats {
            margin-bottom: 15px;
            color: #666;
            font-size: 14px;
          }
          .subtitle {
            font-size: 12px;
            color: #666;
            margin-top: 2px;
          }
          .on-sale { color: #16a34a; font-weight: 500; }
          .off-sale { color: #dc2626; }
          a { color: #2563eb; text-decoration: none; }
          a:hover { text-decoration: underline; }
          #audiobooks-table {
            background: white;
            box-shadow: 0 1px 3px rgba(0,0,0,0.1);
          }
          .generated-at {
            margin-top: 20px;
            font-size: 12px;
            color: #999;
          }
        </style>
      </head>
      <body>
        <h1>Libro.fm Price Tracker</h1>
        <div class="stats">
          Showing <span id="count">#{count}</span> audiobooks
        </div>
        <div id="audiobooks-table"></div>
        <div class="generated-at">Generated: #{generated_at}</div>

        <script id="audiobook-data" type="application/json">
    #{audiobooks_json}
        </script>
        <script id="languages-data" type="application/json">
    #{languages_json}
        </script>

        <script>
    document.addEventListener('DOMContentLoaded', function() {
      const audiobooks = JSON.parse(document.getElementById('audiobook-data').textContent);
      const languages = JSON.parse(document.getElementById('languages-data').textContent);

      function formatDuration(cell) {
        const sec = cell.getValue();
        if (!sec) return "-";
        const h = Math.floor(sec / 3600);
        const m = Math.floor((sec % 3600) / 60);
        return h + "h " + m + "m";
      }

      function formatPrice(cell) {
        const val = cell.getValue();
        if (val == null) return "-";
        return "$" + val.toFixed(2);
      }

      function formatDate(cell) {
        const val = cell.getValue();
        if (!val) return "-";
        const d = new Date(val);
        return d.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' });
      }

      function formatHoursPerDollar(cell) {
        const val = cell.getValue();
        if (val == null) return "-";
        return val.toFixed(2);
      }

      function formatStatus(cell) {
        const val = cell.getValue();
        if (val) {
          return '<span class="on-sale">On Sale</span>';
        } else {
          return '<span class="off-sale">Off Sale</span>';
        }
      }

      function titleFormatter(cell) {
        const row = cell.getRow().getData();
        let html = '<a href="' + row.link + '" target="_blank">' + cell.getValue() + '</a>';
        if (row.subtitle) {
          html += '<div class="subtitle">' + row.subtitle + '</div>';
        }
        return html;
      }

      const table = new Tabulator("#audiobooks-table", {
        data: audiobooks,
        layout: "fitColumns",
        height: "calc(100vh - 150px)",
        virtualDom: true,
        resizableColumns: true,
        movableColumns: true,
        initialSort: [{ column: "sale_price", dir: "asc" }],
        headerFilterPlaceholder: "Filter...",
        columns: [
          { title: "Title", field: "title", headerFilter: "input", formatter: titleFormatter, widthGrow: 2 },
          { title: "Author", field: "author", headerFilter: "input", widthGrow: 1 },
          { title: "Language", field: "language", headerFilter: "list", headerFilterParams: { values: languages, clearable: true } },
          { title: "Sale Price", field: "sale_price", formatter: formatPrice, sorter: "number", hozAlign: "right", headerHozAlign: "right" },
          { title: "Retail", field: "retail_price", formatter: formatPrice, sorter: "number", hozAlign: "right", headerHozAlign: "right" },
          { title: "Lowest", field: "lowest_price", formatter: formatPrice, sorter: "number", hozAlign: "right", headerHozAlign: "right" },
          { title: "Duration", field: "duration_seconds", formatter: formatDuration, sorter: "number", hozAlign: "right", headerHozAlign: "right" },
          { title: "Hr/$", field: "hours_per_dollar", formatter: formatHoursPerDollar, sorter: "number", hozAlign: "right", headerHozAlign: "right" },
          { title: "Series", field: "series_name", headerFilter: "input" },
          { title: "#", field: "series_num", width: 50, hozAlign: "center" },
          { title: "Status", field: "on_sale", formatter: formatStatus, headerFilter: "list", headerFilterParams: { values: { "true": "On Sale", "false": "Off Sale" }, clearable: true } },
          { title: "Updated", field: "last_fetched_at", formatter: formatDate, sorter: "string" }
        ],
        dataFiltered: function(filters, rows) {
          document.getElementById('count').textContent = rows.length;
        }
      });
    });
        </script>
      </body>
    </html>
    """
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

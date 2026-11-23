defmodule Mix.Tasks.Yotox.Icons do
  use Mix.Task

  @shortdoc "Generates local pixel chapter icons (CHAP / number)"
  @moduledoc """
  Generates transparent 16×16 PNGs locally, without authentication or uploads.

      mix yotox.icons --count 44 --output icons/green-ember
      mix yotox.icons --from 41 --count 4 --output icons/samples

  Numbers must be in 1–999. Existing files with matching names are replaced.
  """

  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args, strict: [count: :integer, from: :integer, output: :string])

    first = Keyword.get(opts, :from, 1)
    count = Keyword.get(opts, :count, 1)

    unless rest == [] and invalid == [] and first >= 1 and count >= 1 and
             first + count - 1 <= 999 do
      Mix.raise("Usage: mix yotox.icons [--from 1] [--count 44] [--output icons] (numbers 1–999)")
    end

    output = Keyword.get(opts, :output, "icons")
    File.mkdir_p!(output)

    for number <- first..(first + count - 1) do
      path = Path.join(output, "chapter-#{number}.png")
      File.write!(path, Yotox.ChapterIcon.png(number))
    end

    Mix.shell().info("Generated #{count} chapter icons in #{Path.expand(output)}")
  end
end

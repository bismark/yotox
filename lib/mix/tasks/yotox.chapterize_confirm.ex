defmodule Mix.Tasks.Yotox.ChapterizeConfirm do
  use Mix.Task

  @shortdoc "Confirm silence candidates with a cached local Parakeet model"
  @moduledoc """
      mix yotox.chapterize_confirm REPORT.json [options]

  Uses the Python interpreter alongside parakeet-mlx; override with --python PATH.
  Other arguments are passed to scripts/chapterize_confirm.py (see its --help).
  No application startup. The first run downloads the model to /tmp/yotox-parakeet-models.
  """
  def run(args) do
    {opts, _rest, _} = OptionParser.parse(args, strict: [python: :string])
    executable = System.find_executable("parakeet-mlx")
    python = opts[:python] || (executable && Path.join(Path.dirname(executable), "python"))
    # uv exposes the CLI through a symlink; resolve it to find the tool's interpreter.
    python =
      if !opts[:python] && executable do
        case File.read_link(executable) do
          {:ok, target} ->
            target = Path.expand(target, Path.dirname(executable))
            Path.join(Path.dirname(target), "python")

          _ ->
            python
        end
      else
        python
      end

    unless python && File.exists?(python),
      do:
        Mix.raise(
          "Parakeet Python not found. Pass --python /path/to/parakeet/environment/bin/python"
        )

    # Remove only our --python option; preserve all Python arguments, including flags.
    forwarded = remove_python(args)
    script = Path.expand("../../../scripts/chapterize_confirm.py", __DIR__)

    {_output, status} =
      System.cmd(python, [script | forwarded], into: IO.stream(), stderr_to_stdout: true)

    if status != 0,
      do: Mix.raise("Parakeet confirmation failed (#{status}); completed clips remain cached")
  end

  defp remove_python(["--python", _path | rest]), do: remove_python(rest)
  defp remove_python(["--python=" <> _path | rest]), do: remove_python(rest)
  defp remove_python([arg | rest]), do: [arg | remove_python(rest)]
  defp remove_python([]), do: []
end

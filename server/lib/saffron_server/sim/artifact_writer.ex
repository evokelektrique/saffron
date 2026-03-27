defmodule SaffronServer.Sim.ArtifactWriter do
  @moduledoc false

  @spec write!(map(), Path.t(), keyword()) :: :ok
  def write!(%{runs: [run]} = result, output_path, opts) do
    trace? = Keyword.get(opts, :trace?, false)
    File.mkdir_p!(output_path)
    write_summary!(Path.join(output_path, "summary.json"), run.summary)
    write_ndjson!(Path.join(output_path, "metrics.ndjson"), run.metrics)

    if trace? do
      write_ndjson!(Path.join(output_path, "trace.ndjson"), run.trace)
    end

    write_summary!(Path.join(output_path, "index.json"), %{
      runs: Enum.map(result.runs, & &1.summary)
    })

    :ok
  end

  def write!(%{runs: runs}, output_path, opts) do
    trace? = Keyword.get(opts, :trace?, false)
    File.mkdir_p!(output_path)

    Enum.each(runs, fn run ->
      run_dir =
        Path.join(
          output_path,
          "#{run.scenario_id}-#{run.profile_id}-#{run.seed}"
        )

      File.mkdir_p!(run_dir)
      write_summary!(Path.join(run_dir, "summary.json"), run.summary)
      write_ndjson!(Path.join(run_dir, "metrics.ndjson"), run.metrics)

      if trace? do
        write_ndjson!(Path.join(run_dir, "trace.ndjson"), run.trace)
      end
    end)

    write_summary!(Path.join(output_path, "index.json"), %{runs: Enum.map(runs, & &1.summary)})
    :ok
  end

  defp write_summary!(path, data) do
    File.write!(path, Jason.encode_to_iodata!(data, pretty: true))
  end

  defp write_ndjson!(path, rows) do
    iodata =
      Enum.map(rows, fn row ->
        [Jason.encode_to_iodata!(row), "\n"]
      end)

    File.write!(path, iodata)
  end
end

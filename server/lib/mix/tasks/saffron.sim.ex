defmodule Mix.Tasks.Saffron.Sim do
  @moduledoc """
  Runs the deterministic Saffron simulation harness.
  """

  use Mix.Task

  @shortdoc "Run simulation scenarios"

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _argv, invalid} =
      OptionParser.parse(args,
        strict: [
          scenario: :string,
          profile: :string,
          seed: :integer,
          output: :string,
          trace: :string
        ]
      )

    if invalid != [] do
      Mix.raise("invalid simulation options: #{inspect(invalid)}")
    end

    result =
      SaffronServer.Sim.run(
        scenario: Keyword.get(opts, :scenario, "healthy_owner_exit"),
        profile: Keyword.get(opts, :profile, "p_steady"),
        seed: Keyword.get(opts, :seed, 1),
        output: Keyword.get(opts, :output),
        trace: parse_bool(Keyword.get(opts, :trace, "false"))
      )

    Enum.each(result.runs, fn run ->
      Mix.shell().info(
        "#{run.scenario_id}/#{run.profile_id} seed=#{run.seed} status=#{run.summary.run_status} " <>
          "success=#{run.summary.requests_succeeded} failed=#{run.summary.requests_failed} " <>
          "route=#{run.summary.current_route}"
      )
    end)
  end

  defp parse_bool(true), do: true
  defp parse_bool(false), do: false
  defp parse_bool("true"), do: true
  defp parse_bool("false"), do: false
  defp parse_bool(value), do: Mix.raise("invalid boolean value for --trace: #{inspect(value)}")
end

defmodule SaffronServer.Sim do
  @moduledoc """
  Deterministic simulation harness entrypoint for the server-side protocol.
  """

  alias SaffronServer.Config.Profile
  alias SaffronServer.Sim.{ArtifactWriter, Runner, Scenarios}

  @type run_result :: %{
          scenario_id: atom(),
          profile_id: Profile.profile_id(),
          seed: non_neg_integer(),
          summary: map(),
          metrics: [map()],
          trace: [map()]
        }

  @spec run(keyword()) :: %{runs: [run_result()]}
  def run(opts \\ []) do
    scenario_ids = expand_scenarios(Keyword.get(opts, :scenario, :healthy_owner_exit))
    profile_ids = expand_profiles(Keyword.get(opts, :profile, :p_steady))
    seed = Keyword.get(opts, :seed, 1)
    trace? = Keyword.get(opts, :trace, false)
    output = Keyword.get(opts, :output)

    runs =
      for scenario_id <- scenario_ids,
          profile_id <- profile_ids do
        scenario = Scenarios.fetch!(scenario_id)
        profile = Profile.preset!(profile_id)
        Runner.run(scenario, profile, seed: seed, trace: trace?)
      end

    result = %{runs: runs}

    if output do
      ArtifactWriter.write!(result, output, trace?: trace?)
    end

    result
  end

  @spec scenario_names() :: [atom()]
  def scenario_names do
    Scenarios.names()
  end

  @spec profile_names() :: [Profile.profile_id()]
  def profile_names do
    [:p_scarce, :p_steady, :p_opportunistic]
  end

  defp expand_scenarios(:all), do: scenario_names()
  defp expand_scenarios("all"), do: scenario_names()
  defp expand_scenarios(name) when is_atom(name), do: [name]

  defp expand_scenarios(name) when is_binary(name) do
    [String.to_existing_atom(name)]
  rescue
    ArgumentError ->
      raise ArgumentError, "unknown simulation scenario #{inspect(name)}"
  end

  defp expand_profiles(:all), do: profile_names()
  defp expand_profiles("all"), do: profile_names()
  defp expand_profiles(name) when is_atom(name), do: [name]

  defp expand_profiles(name) when is_binary(name) do
    [String.to_existing_atom(name)]
  rescue
    ArgumentError ->
      raise ArgumentError, "unknown simulation profile #{inspect(name)}"
  end
end

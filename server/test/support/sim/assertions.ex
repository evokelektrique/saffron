defmodule SaffronServer.Test.SimAssertions do
  @moduledoc false

  def single_run!(opts) do
    %{runs: [run]} = SaffronServer.Sim.run(opts)
    run
  end

  def metric_names(run) do
    run.metrics |> Enum.map(& &1.metric_name) |> Enum.uniq()
  end

  def assert_metric(run, name) do
    unless Enum.any?(run.metrics, &(&1.metric_name == name)) do
      raise ExUnit.AssertionError,
        left: metric_names(run),
        right: name,
        message: "expected metric #{inspect(name)} to be present"
    end

    true
  end

  def assert_metric(run, name, labels) when is_map(labels) do
    unless Enum.any?(run.metrics, &metric_match?(&1, name, labels)) do
      raise ExUnit.AssertionError,
        left: Enum.filter(run.metrics, &(&1.metric_name == name)),
        right: %{metric_name: name, labels: labels},
        message: "expected metric #{inspect(name)} with labels #{inspect(labels)} to be present"
    end

    true
  end

  def assert_trace(run, event, labels \\ %{}) do
    unless Enum.any?(run.trace, &trace_match?(&1, event, labels)) do
      raise ExUnit.AssertionError,
        left: Enum.filter(run.trace, &(&1.event == event)),
        right: %{event: event, labels: labels},
        message: "expected trace #{inspect(event)} with labels #{inspect(labels)} to be present"
    end

    true
  end

  def assert_summary(run, key, value) do
    actual = Map.fetch!(run.summary, key)

    unless actual == value do
      raise ExUnit.AssertionError,
        left: actual,
        right: value,
        message: "expected summary #{inspect(key)} to equal #{inspect(value)}"
    end

    true
  end

  defp metric_match?(metric, name, labels) do
    metric.metric_name == name and subset_match?(metric.labels, labels)
  end

  defp trace_match?(trace, event, labels) do
    trace.event == event and subset_match?(trace.labels, labels)
  end

  defp subset_match?(source, expected) do
    Enum.all?(expected, fn {key, value} -> Map.get(source, key) == value end)
  end
end

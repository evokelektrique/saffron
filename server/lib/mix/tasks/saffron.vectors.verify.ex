defmodule Mix.Tasks.Saffron.Vectors.Verify do
  @moduledoc """
  Runs the fixture-backed vector conformance suite.
  """

  use Mix.Task

  @shortdoc "Run vector conformance tests"

  @impl true
  def run(args) do
    Mix.Task.run("cmd", ["env", "MIX_ENV=test", "mix", "test", "--only", "vector" | args])
  end
end

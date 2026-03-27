defmodule SaffronServer.Config.Cluster do
  @moduledoc """
  Cluster formation settings for distributed prototype runs.
  """

  @enforce_keys [:enabled, :topologies]
  defstruct [:enabled, :topologies]

  @type topology :: {atom(), keyword()}

  @type t :: %__MODULE__{
          enabled: boolean(),
          topologies: [topology()]
        }
end

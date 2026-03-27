defmodule SaffronServer.Config.Service do
  @moduledoc """
  Foundation-level enablement and option container for one subsystem.
  """

  @type service_name :: :gateway | :mesh | :exit | :simulation

  @enforce_keys [:name, :enabled, :opts]
  defstruct [:name, :enabled, :opts]

  @type t :: %__MODULE__{
          name: service_name(),
          enabled: boolean(),
          opts: map()
        }
end

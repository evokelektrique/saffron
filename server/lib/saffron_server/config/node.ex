defmodule SaffronServer.Config.Node do
  @moduledoc """
  Identity and role configuration for the local node.
  """

  @type role :: :owner | :forwarder | :exit | :owner_exit

  @enforce_keys [:role, :name, :service_id]
  defstruct [:role, :name, :service_id]

  @type t :: %__MODULE__{
          role: role(),
          name: String.t(),
          service_id: String.t()
        }
end

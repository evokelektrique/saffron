defmodule SaffronServer.Config.OperatorState do
  @moduledoc """
  Production operator-state durability settings.
  """

  @enforce_keys [:enabled, :dir, :snapshot_file, :events_file, :max_events]
  defstruct [:enabled, :dir, :snapshot_file, :events_file, :max_events]

  @type t :: %__MODULE__{
          enabled: boolean(),
          dir: String.t() | nil,
          snapshot_file: String.t(),
          events_file: String.t(),
          max_events: pos_integer()
        }
end

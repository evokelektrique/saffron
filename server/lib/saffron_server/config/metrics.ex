defmodule SaffronServer.Config.Metrics do
  @moduledoc """
  Enablement settings for bounded metrics export.
  """

  @enforce_keys [:enabled, :snapshot_enabled, :snapshot_path, :snapshot_interval_ms]
  defstruct [:enabled, :snapshot_enabled, :snapshot_path, :snapshot_interval_ms]

  @type t :: %__MODULE__{
          enabled: boolean(),
          snapshot_enabled: boolean(),
          snapshot_path: String.t() | nil,
          snapshot_interval_ms: pos_integer()
        }
end

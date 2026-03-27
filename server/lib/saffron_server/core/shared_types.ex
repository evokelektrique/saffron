defmodule SaffronServer.Core.GatewayRecord do
  @moduledoc """
  Typed gateway candidate record used by later selection and trust logic.
  """

  @enforce_keys [:gateway_id, :service_id, :path_family_set, :priority_class]
  defstruct [
    :gateway_id,
    :service_id,
    :path_family_set,
    :priority_class,
    :validity_hint,
    :region_hint,
    :replacement_group,
    :capacity_hint,
    :operator_hint
  ]

  @type t :: %__MODULE__{
          gateway_id: String.t() | binary(),
          service_id: String.t() | binary(),
          path_family_set: [atom()],
          priority_class: atom() | integer(),
          validity_hint: term(),
          region_hint: term(),
          replacement_group: term(),
          capacity_hint: term(),
          operator_hint: term()
        }
end

defmodule SaffronServer.Core.PathState do
  @moduledoc """
  Per-path transport sizing and health state.
  """

  @type budget_class :: :b0 | :b1 | :b2 | :b3 | :b4

  @enforce_keys [:path_id, :budget_class, :fragment_budget, :health_score]
  defstruct [
    :path_id,
    :budget_class,
    :fragment_budget,
    :health_score,
    successes: 0,
    failures: 0,
    timeouts: 0,
    corruptions: 0
  ]

  @type t :: %__MODULE__{
          path_id: term(),
          budget_class: budget_class(),
          fragment_budget: non_neg_integer(),
          health_score: float(),
          successes: non_neg_integer(),
          failures: non_neg_integer(),
          timeouts: non_neg_integer(),
          corruptions: non_neg_integer()
        }
end

defmodule SaffronServer.Core.Route do
  @moduledoc """
  Mesh route metadata owned by the owner gateway.
  """

  @enforce_keys [
    :route_id,
    :owner_gateway_id_ref,
    :exit_gateway_id_ref,
    :hop_sequence,
    :validity_epoch
  ]
  defstruct [
    :route_id,
    :owner_gateway_id_ref,
    :forwarder_gateway_id_ref,
    :exit_gateway_id_ref,
    :hop_sequence,
    :validity_epoch,
    :lifetime_ms,
    :standby?
  ]

  @type hop_role :: :owner | :forwarder | :exit

  @type t :: %__MODULE__{
          route_id: non_neg_integer(),
          owner_gateway_id_ref: non_neg_integer(),
          forwarder_gateway_id_ref: non_neg_integer() | nil,
          exit_gateway_id_ref: non_neg_integer(),
          hop_sequence: [hop_role()],
          validity_epoch: non_neg_integer(),
          lifetime_ms: non_neg_integer() | nil,
          standby?: boolean() | nil
        }
end

defmodule SaffronServer.Core.Session do
  @moduledoc """
  Typed client-facing session state shape shared by later server roles.
  """

  alias SaffronServer.Config.Profile

  @type phase :: :pending | :establishing | :active | :degraded | :resuming | :closing | :expired

  @enforce_keys [:session_id, :epoch_id, :phase, :mode, :profile]
  defstruct [
    :session_id,
    :epoch_id,
    :phase,
    :mode,
    :profile,
    send_seq: 0,
    recv_seq_floor: 0,
    ack_ranges: nil,
    replay_window: nil,
    max_inflight: 0,
    session_recovery_token_ref: nil,
    path_binding_set: MapSet.new()
  ]

  @type t :: %__MODULE__{
          session_id: non_neg_integer(),
          epoch_id: non_neg_integer(),
          phase: phase(),
          mode: Profile.mode(),
          profile: Profile.t(),
          send_seq: non_neg_integer(),
          recv_seq_floor: non_neg_integer(),
          ack_ranges: term(),
          replay_window: term(),
          max_inflight: non_neg_integer(),
          session_recovery_token_ref: binary() | nil,
          path_binding_set: MapSet.t()
        }
end

defmodule SaffronServer.Core.Stream do
  @moduledoc """
  Typed logical stream state.
  """

  @type state :: :open | :half_closed_local | :half_closed_remote | :reset | :closed
  @type priority :: :control | :interactive | :background

  @enforce_keys [:stream_id, :state, :priority]
  defstruct [:stream_id, :state, :priority, bytes_sent: 0, bytes_received: 0]

  @type t :: %__MODULE__{
          stream_id: non_neg_integer(),
          state: state(),
          priority: priority(),
          bytes_sent: non_neg_integer(),
          bytes_received: non_neg_integer()
        }
end

defmodule SaffronServer.Sim.Scenario do
  @moduledoc """
  Deterministic simulation scenario definition used by the internal harness.

  Scenario records describe workload, topology, impairments, and auth mode.
  Supported impairments stay bounded to transport pressure, bootstrap lifecycle,
  gateway retirement via bootstrap replacement, and route return toggles. The
  simulator remains an internal regression tool, not a second runtime
  implementation.
  """

  @type topology :: :owner_exit | :owner_forwarder_exit
  @type auth_mode :: :active_first | :recovery_smoke_success | :recovery_smoke_failure
  @type impairment_type ::
          :loss_rate
          | :extra_delay_ms
          | :resolver_churn_rate
          | :budget_class
          | :forwarder_up
          | :exit_up
          | :bootstrap_expire
          | :bootstrap_replace
          | :gateway_retire
          | :force_degraded
          | :session_recovery

  @enforce_keys [
    :id,
    :description,
    :topology,
    :auth_mode,
    :base_budget_class,
    :base_latency_ms,
    :workload,
    :impairments
  ]
  defstruct [
    :id,
    :description,
    :topology,
    :auth_mode,
    :base_budget_class,
    :base_latency_ms,
    :workload,
    :impairments
  ]

  @type t :: %__MODULE__{
          id: atom(),
          description: binary(),
          topology: topology(),
          auth_mode: auth_mode(),
          base_budget_class: :b0 | :b1 | :b2 | :b3 | :b4,
          base_latency_ms: non_neg_integer(),
          workload: [map()],
          impairments: [map()]
        }
end

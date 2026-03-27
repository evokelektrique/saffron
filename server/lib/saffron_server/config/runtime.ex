defmodule SaffronServer.Config.Runtime do
  @moduledoc """
  Top-level typed runtime configuration for the server application.
  """

  alias SaffronServer.Bootstrap
  alias SaffronServer.Config.{Cluster, Metrics, Node, OperatorState, Profile, Service}

  @enforce_keys [
    :posture,
    :node,
    :bootstrap,
    :bootstrap_state,
    :cluster,
    :operator_state,
    :profile,
    :metrics,
    :gateway,
    :mesh,
    :exit,
    :simulation
  ]
  defstruct [
    :posture,
    :node,
    :bootstrap,
    :bootstrap_state,
    :cluster,
    :operator_state,
    :profile,
    :metrics,
    :gateway,
    :mesh,
    :exit,
    :simulation
  ]

  @type t :: %__MODULE__{
          posture: :prototype | :production,
          node: Node.t(),
          bootstrap: Bootstrap.t(),
          bootstrap_state: :loaded | :validated | :active | :stale | :revoked | :rejected,
          cluster: Cluster.t(),
          operator_state: OperatorState.t(),
          profile: Profile.t(),
          metrics: Metrics.t(),
          gateway: Service.t(),
          mesh: Service.t(),
          exit: Service.t(),
          simulation: Service.t()
        }
end

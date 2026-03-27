defmodule SaffronServer.Mesh.Peer do
  @moduledoc """
  Static or discovered mesh peer definition used by the coordinator.

  Peer records describe reachable nodes and their intended role; they do not
  grant route authority on their own.
  """

  @enforce_keys [
    :node_id_ref,
    :role,
    :host,
    :port,
    :admission,
    :topology_generation,
    :accepted_identity_keys
  ]
  defstruct [
    :node_id_ref,
    :role,
    :host,
    :port,
    :admission,
    :topology_generation,
    :accepted_identity_keys
  ]

  @type role :: :owner | :forwarder | :exit | :owner_exit
  @type admission :: :admitted | :retired

  @type t :: %__MODULE__{
          node_id_ref: non_neg_integer(),
          role: role(),
          host: :inet.ip_address() | charlist() | String.t(),
          port: :inet.port_number(),
          admission: admission(),
          topology_generation: String.t(),
          accepted_identity_keys: [SaffronServer.Mesh.PeerIdentityKey.t()]
        }
end

defmodule SaffronServer.Mesh.PeerIdentityKey do
  @moduledoc """
  Enrolled remote mesh identity key accepted for one peer.
  """

  @enforce_keys [:key_id, :generation, :public_key]
  defstruct [:key_id, :generation, :public_key]

  @type t :: %__MODULE__{
          key_id: String.t(),
          generation: String.t(),
          public_key: binary()
        }
end

defmodule SaffronServer.Mesh.RouteContext do
  @moduledoc """
  Owner-assigned route state for one session path through the mesh.

  Only the owner route manager creates and replaces these records. Forwarders
  and exits receive derived install state but do not become session owners.
  """

  @type direction :: :forward | :reverse

  @enforce_keys [
    :route_id,
    :session_ref,
    :owner_id_ref,
    :exit_id_ref,
    :hop_count,
    :route_secret,
    :created_at_ms
  ]
  defstruct [
    :route_id,
    :session_ref,
    :owner_id_ref,
    :forwarder_id_ref,
    :exit_id_ref,
    :hop_count,
    :route_secret,
    :created_at_ms,
    :score,
    :shape,
    fallback?: false
  ]

  @type t :: %__MODULE__{
          route_id: non_neg_integer(),
          session_ref: non_neg_integer(),
          owner_id_ref: non_neg_integer(),
          forwarder_id_ref: non_neg_integer() | nil,
          exit_id_ref: non_neg_integer(),
          hop_count: pos_integer(),
          route_secret: binary(),
          created_at_ms: integer(),
          score: integer() | nil,
          shape: :owner_forwarder_exit | :owner_exit | :owner_local_exit | nil,
          fallback?: boolean()
        }
end

defmodule SaffronServer.Mesh.RouteInstall do
  @moduledoc """
  Minimal route-install payload sent from the owner to forwarder and exit roles.

  This record contains only route-local forwarding material. It deliberately
  excludes client-facing session authority.
  """

  @enforce_keys [
    :route_id,
    :owner_id_ref,
    :forwarder_id_ref,
    :exit_id_ref,
    :hop_count,
    :route_secret
  ]
  defstruct [:route_id, :owner_id_ref, :forwarder_id_ref, :exit_id_ref, :hop_count, :route_secret]

  @type t :: %__MODULE__{
          route_id: non_neg_integer(),
          owner_id_ref: non_neg_integer(),
          forwarder_id_ref: non_neg_integer() | nil,
          exit_id_ref: non_neg_integer(),
          hop_count: pos_integer(),
          route_secret: binary()
        }
end

defmodule SaffronServer.Mesh.Inflight do
  @moduledoc """
  Route-local inflight tracking for forward or reverse mesh delivery.

  Inflight records are bounded retry state used by the owner and exit for
  acknowledgement-driven retransmit handling.
  """

  alias SaffronServer.Mesh.RouteContext

  @enforce_keys [
    :route,
    :direction,
    :mesh_sequence,
    :mesh_fragment_id,
    :stream_id,
    :payload_bytes,
    :payload_offset,
    :payload_length,
    :timer_ref
  ]
  defstruct [
    :route,
    :direction,
    :mesh_sequence,
    :mesh_fragment_id,
    :stream_id,
    :payload_bytes,
    :payload_offset,
    :payload_length,
    :timer_ref,
    :binding_key,
    retries: 0
  ]

  @type t :: %__MODULE__{
          route: RouteContext.t(),
          direction: RouteContext.direction(),
          mesh_sequence: non_neg_integer(),
          mesh_fragment_id: non_neg_integer(),
          stream_id: non_neg_integer(),
          payload_bytes: binary(),
          payload_offset: non_neg_integer(),
          payload_length: non_neg_integer(),
          timer_ref: reference(),
          binding_key: tuple() | nil,
          retries: non_neg_integer()
        }
end

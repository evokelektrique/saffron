defmodule SaffronServer.Gateway.RequestContext do
  @moduledoc """
  Decoded DNS request context handed from the listener and carrier adapter into
  the owner gateway pipeline.

  This struct owns only request metadata and the carried payload bytes. It does
  not imply authentication success or session lookup.
  """

  @enforce_keys [:dns_id, :rd, :domain, :query]
  defstruct [
    :dns_id,
    :rd,
    :domain,
    :query,
    :source_ip,
    :source_port,
    :fragment_scope,
    payload: nil
  ]

  @type fragment_scope :: {:dns_qname_txt, String.t(), atom(), atom(), boolean()}

  @type t :: %__MODULE__{
          dns_id: non_neg_integer(),
          rd: boolean(),
          domain: charlist(),
          query: tuple(),
          source_ip: :inet.ip_address() | nil,
          source_port: :inet.port_number() | nil,
          fragment_scope: fragment_scope() | nil,
          payload: binary() | nil
        }
end

defmodule SaffronServer.Gateway.PendingAuthContext do
  @moduledoc """
  Bounded pending-auth state for one in-flight establishment attempt.

  The pending-auth store owns this record until the attempt either completes,
  expires, or is rejected. Active-session state must not be created from this
  record until explicit establishment completion succeeds.
  """

  alias SaffronServer.Core.Authentication.Establishment.Pending

  @enforce_keys [:pending_ref, :inserted_at_ms, :pending]
  defstruct [:pending_ref, :inserted_at_ms, :pending, :timer_ref]

  @type t :: %__MODULE__{
          pending_ref: non_neg_integer(),
          inserted_at_ms: non_neg_integer(),
          pending: Pending.t(),
          timer_ref: reference() | nil
        }
end

defmodule SaffronServer.Gateway.CarrierFragment do
  @moduledoc """
  Lab-only DNS carrier fragment assembled before protocol bytes are parsed.

  This exists only at the DNS adapter boundary and must never be treated as
  authenticated transport state.
  """

  @enforce_keys [:carrier_id, :index, :total, :chunk]
  defstruct [:carrier_id, :index, :total, :chunk]

  @type t :: %__MODULE__{
          carrier_id: binary(),
          index: non_neg_integer(),
          total: pos_integer(),
          chunk: binary()
        }
end

defmodule SaffronServer.Gateway.DownlinkItem do
  @moduledoc """
  Owner-side queued response item awaiting the next client response opportunity.

  The response scheduler uses `priority` and `message_class` from this struct to
  preserve the documented packing order under bounded queue pressure.
  """

  @type priority :: :control | :interactive | :foreground | :background
  @type message_class :: :data | :control | :error | :keepalive

  @enforce_keys [:priority, :message_class]
  defstruct [
    :priority,
    :message_class,
    stream_id: 1,
    body_flags: 0,
    payload: <<>>,
    control_type: 0,
    control_flags: 0,
    error_code: 0
  ]

  @type t :: %__MODULE__{
          priority: priority(),
          message_class: message_class(),
          stream_id: non_neg_integer(),
          body_flags: non_neg_integer(),
          payload: binary(),
          control_type: non_neg_integer(),
          control_flags: non_neg_integer(),
          error_code: non_neg_integer()
        }

  @spec size(t()) :: non_neg_integer()
  def size(%__MODULE__{payload: payload}), do: byte_size(payload)
end

defmodule SaffronServer.Gateway.SessionState do
  @moduledoc """
  Authoritative owner-side session state for one authenticated client session.

  This record is owned only by `SaffronServer.Gateway.Session`. It contains the
  replay window, reassembly buffers, downlink queues, traffic secrets, and
  gateway-mode state that must remain session-authoritative at the owner.
  """

  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.{AckRange, PathState, Reassembly, ReplayWindow, Stream}

  @enforce_keys [
    :session_ref,
    :epoch_ref,
    :gateway_state,
    :mode,
    :profile,
    :established_at_ms,
    :send_sequence,
    :replay_window,
    :reassembly,
    :traffic_secret_c2g,
    :traffic_secret_g2c,
    :mesh_traffic_secret,
    :mesh_nonce_base,
    :nonce_base_c2g,
    :nonce_base_g2c,
    :upload_sink
  ]
  defstruct [
    :session_ref,
    :epoch_ref,
    :bootstrap_record_id,
    :authorization_revocation_handle,
    :gateway_state,
    :mode,
    :profile,
    :established_at_ms,
    :send_sequence,
    :replay_window,
    :reassembly,
    :traffic_secret_c2g,
    :traffic_secret_g2c,
    :mesh_traffic_secret,
    :mesh_nonce_base,
    :nonce_base_c2g,
    :nonce_base_g2c,
    :upload_sink,
    :credential_expires_at_unix,
    :last_client_activity_ms,
    :last_keepalive_at_ms,
    :close_reason,
    :credential_expiry_timer_ref,
    :close_grace_timer_ref,
    renewable?: true,
    renewal_block_reason: nil,
    current_path_id: nil,
    current_fragment_budget: nil,
    capability_snapshot: nil,
    stream_table: %{},
    outbound_inflight: %{},
    path_states: %{},
    pending_ack_ranges: [],
    control_queue: [],
    interactive_queue: [],
    foreground_queue: [],
    background_queue: [],
    queue_bytes: %{control: 0, interactive: 0, foreground: 0, background: 0},
    queue_pressure_events: 0
  ]

  @type t :: %__MODULE__{
          session_ref: non_neg_integer(),
          epoch_ref: non_neg_integer(),
          bootstrap_record_id: String.t() | nil,
          authorization_revocation_handle: String.t() | nil,
          gateway_state: atom(),
          mode: Profile.mode(),
          profile: Profile.t(),
          established_at_ms: integer(),
          send_sequence: non_neg_integer(),
          replay_window: ReplayWindow.t(),
          reassembly: Reassembly.t(),
          traffic_secret_c2g: binary(),
          traffic_secret_g2c: binary(),
          mesh_traffic_secret: binary(),
          mesh_nonce_base: binary(),
          nonce_base_c2g: binary(),
          nonce_base_g2c: binary(),
          upload_sink: module(),
          credential_expires_at_unix: non_neg_integer() | nil,
          last_client_activity_ms: integer() | nil,
          last_keepalive_at_ms: integer() | nil,
          close_reason: atom() | nil,
          credential_expiry_timer_ref: reference() | nil,
          close_grace_timer_ref: reference() | nil,
          renewable?: boolean(),
          renewal_block_reason: atom() | nil,
          current_path_id: term() | nil,
          current_fragment_budget: non_neg_integer() | nil,
          capability_snapshot: %{type: non_neg_integer(), body: binary()} | nil,
          stream_table: %{non_neg_integer() => Stream.t()},
          outbound_inflight: %{non_neg_integer() => map()},
          path_states: %{term() => PathState.t()},
          pending_ack_ranges: [AckRange.t()],
          control_queue: [SaffronServer.Gateway.DownlinkItem.t()],
          interactive_queue: [SaffronServer.Gateway.DownlinkItem.t()],
          foreground_queue: [SaffronServer.Gateway.DownlinkItem.t()],
          background_queue: [SaffronServer.Gateway.DownlinkItem.t()],
          queue_bytes: %{atom() => non_neg_integer()},
          queue_pressure_events: non_neg_integer()
        }
end

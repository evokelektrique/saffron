defmodule SaffronServer.Config.Profile do
  @moduledoc """
  Typed operating profile bundle derived from the protocol operating profiles.
  """

  defmodule Timers do
    @moduledoc """
    Timer policy bundle for one operating profile.
    """

    @enforce_keys [
      :auth_ms,
      :rto_initial_ms,
      :rto_max_ms,
      :keepalive_ms,
      :backoff_floor_ms,
      :backoff_cap_ms,
      :session_recovery_ms,
      :close_grace_ms,
      :credential_ms
    ]
    defstruct [
      :auth_ms,
      :rto_initial_ms,
      :rto_max_ms,
      :keepalive_ms,
      :backoff_floor_ms,
      :backoff_cap_ms,
      :session_recovery_ms,
      :close_grace_ms,
      :credential_ms
    ]

    @type t :: %__MODULE__{
            auth_ms: pos_integer(),
            rto_initial_ms: pos_integer(),
            rto_max_ms: pos_integer(),
            keepalive_ms: pos_integer(),
            backoff_floor_ms: pos_integer(),
            backoff_cap_ms: pos_integer(),
            session_recovery_ms: pos_integer(),
            close_grace_ms: pos_integer(),
            credential_ms: pos_integer()
          }
  end

  defmodule Retries do
    @moduledoc """
    Retry-budget policy bundle for one operating profile.
    """

    @enforce_keys [
      :path_budget,
      :auth_budget,
      :data_budget,
      :session_recovery_budget,
      :close_budget
    ]
    defstruct [:path_budget, :auth_budget, :data_budget, :session_recovery_budget, :close_budget]

    @type t :: %__MODULE__{
            path_budget: non_neg_integer(),
            auth_budget: non_neg_integer(),
            data_budget: non_neg_integer(),
            session_recovery_budget: non_neg_integer(),
            close_budget: non_neg_integer()
          }
  end

  defmodule QueueLimits do
    @moduledoc """
    Queue byte and item limits for owner-side scheduling under one profile.
    """

    @enforce_keys [
      :control_queue_bytes,
      :control_queue_items,
      :interactive_queue_bytes,
      :interactive_queue_items,
      :background_queue_bytes,
      :background_queue_items
    ]
    defstruct [
      :control_queue_bytes,
      :control_queue_items,
      :interactive_queue_bytes,
      :interactive_queue_items,
      :background_queue_bytes,
      :background_queue_items
    ]

    @type t :: %__MODULE__{
            control_queue_bytes: pos_integer(),
            control_queue_items: pos_integer(),
            interactive_queue_bytes: pos_integer(),
            interactive_queue_items: pos_integer(),
            background_queue_bytes: pos_integer(),
            background_queue_items: pos_integer()
          }
  end

  defmodule StreamLimits do
    @moduledoc """
    Stream and inflight fragment limits for one operating profile.
    """

    @enforce_keys [
      :active_streams,
      :reserved_control_streams,
      :background_streams,
      :max_inflight_fragments
    ]
    defstruct [
      :active_streams,
      :reserved_control_streams,
      :background_streams,
      :max_inflight_fragments
    ]

    @type t :: %__MODULE__{
            active_streams: pos_integer(),
            reserved_control_streams: pos_integer(),
            background_streams: non_neg_integer(),
            max_inflight_fragments: pos_integer()
          }
  end

  defmodule ModePolicy do
    @moduledoc """
    Mode-upgrade and downgrade policy thresholds for one operating profile.
    """

    @enforce_keys [
      :downgrade_window_ms,
      :upgrade_window_ms,
      :impairment_threshold,
      :recovery_threshold,
      :path_diversity_minimum
    ]
    defstruct [
      :downgrade_window_ms,
      :upgrade_window_ms,
      :impairment_threshold,
      :recovery_threshold,
      :path_diversity_minimum
    ]

    @type t :: %__MODULE__{
            downgrade_window_ms: pos_integer(),
            upgrade_window_ms: pos_integer(),
            impairment_threshold: float(),
            recovery_threshold: float(),
            path_diversity_minimum: pos_integer()
          }
  end

  @type profile_id :: :p_scarce | :p_steady | :p_opportunistic
  @type mode :: :scarce | :steady | :opportunistic

  @enforce_keys [
    :id,
    :default_mode,
    :allowed_upgrades,
    :allowed_downgrades,
    :timers,
    :retries,
    :queues,
    :streams,
    :mode_policy,
    :telemetry_policy,
    :session_recovery_policy
  ]
  defstruct [
    :id,
    :default_mode,
    :allowed_upgrades,
    :allowed_downgrades,
    :timers,
    :retries,
    :queues,
    :streams,
    :mode_policy,
    :telemetry_policy,
    :session_recovery_policy
  ]

  @type t :: %__MODULE__{
          id: profile_id(),
          default_mode: mode(),
          allowed_upgrades: [mode()],
          allowed_downgrades: [mode()],
          timers: Timers.t(),
          retries: Retries.t(),
          queues: QueueLimits.t(),
          streams: StreamLimits.t(),
          mode_policy: ModePolicy.t(),
          telemetry_policy: :counters_only | :coarse_aggregates | :short_window_aggregates,
          session_recovery_policy:
            :conservative_optional | :recommended | :recommended_tightly_bounded
        }

  @spec preset!(profile_id()) :: t()
  def preset!(:p_scarce) do
    %__MODULE__{
      id: :p_scarce,
      default_mode: :scarce,
      allowed_upgrades: [:steady],
      allowed_downgrades: [],
      timers: %Timers{
        auth_ms: 5_000,
        rto_initial_ms: 1_200,
        rto_max_ms: 8_000,
        keepalive_ms: 6_000,
        backoff_floor_ms: 3_000,
        backoff_cap_ms: 60_000,
        session_recovery_ms: 30_000,
        close_grace_ms: 4_000,
        credential_ms: 30 * 60 * 1000
      },
      retries: %Retries{
        path_budget: 2,
        auth_budget: 1,
        data_budget: 2,
        session_recovery_budget: 1,
        close_budget: 1
      },
      queues: %QueueLimits{
        control_queue_bytes: 64 * 1024,
        control_queue_items: 128,
        interactive_queue_bytes: 128 * 1024,
        interactive_queue_items: 128,
        background_queue_bytes: 16 * 1024,
        background_queue_items: 16
      },
      streams: %StreamLimits{
        active_streams: 4,
        reserved_control_streams: 1,
        background_streams: 1,
        max_inflight_fragments: 4
      },
      mode_policy: %ModePolicy{
        downgrade_window_ms: 5_000,
        upgrade_window_ms: 30_000,
        impairment_threshold: 0.35,
        recovery_threshold: 0.8,
        path_diversity_minimum: 1
      },
      telemetry_policy: :counters_only,
      session_recovery_policy: :conservative_optional
    }
  end

  def preset!(:p_steady) do
    %__MODULE__{
      id: :p_steady,
      default_mode: :steady,
      allowed_upgrades: [:opportunistic],
      allowed_downgrades: [:scarce],
      timers: %Timers{
        auth_ms: 4_000,
        rto_initial_ms: 800,
        rto_max_ms: 7_000,
        keepalive_ms: 3_000,
        backoff_floor_ms: 2_000,
        backoff_cap_ms: 60_000,
        session_recovery_ms: 45_000,
        close_grace_ms: 5_000,
        credential_ms: 45 * 60 * 1000
      },
      retries: %Retries{
        path_budget: 3,
        auth_budget: 2,
        data_budget: 4,
        session_recovery_budget: 1,
        close_budget: 2
      },
      queues: %QueueLimits{
        control_queue_bytes: 96 * 1024,
        control_queue_items: 192,
        interactive_queue_bytes: 256 * 1024,
        interactive_queue_items: 256,
        background_queue_bytes: 128 * 1024,
        background_queue_items: 128
      },
      streams: %StreamLimits{
        active_streams: 8,
        reserved_control_streams: 1,
        background_streams: 2,
        max_inflight_fragments: 8
      },
      mode_policy: %ModePolicy{
        downgrade_window_ms: 5_000,
        upgrade_window_ms: 20_000,
        impairment_threshold: 0.5,
        recovery_threshold: 0.85,
        path_diversity_minimum: 1
      },
      telemetry_policy: :coarse_aggregates,
      session_recovery_policy: :recommended
    }
  end

  def preset!(:p_opportunistic) do
    %__MODULE__{
      id: :p_opportunistic,
      default_mode: :opportunistic,
      allowed_upgrades: [],
      allowed_downgrades: [:steady, :scarce],
      timers: %Timers{
        auth_ms: 3_000,
        rto_initial_ms: 500,
        rto_max_ms: 5_000,
        keepalive_ms: 2_000,
        backoff_floor_ms: 2_000,
        backoff_cap_ms: 30_000,
        session_recovery_ms: 30_000,
        close_grace_ms: 5_000,
        credential_ms: 30 * 60 * 1000
      },
      retries: %Retries{
        path_budget: 4,
        auth_budget: 2,
        data_budget: 5,
        session_recovery_budget: 1,
        close_budget: 2
      },
      queues: %QueueLimits{
        control_queue_bytes: 128 * 1024,
        control_queue_items: 256,
        interactive_queue_bytes: 512 * 1024,
        interactive_queue_items: 512,
        background_queue_bytes: 256 * 1024,
        background_queue_items: 256
      },
      streams: %StreamLimits{
        active_streams: 16,
        reserved_control_streams: 1,
        background_streams: 4,
        max_inflight_fragments: 16
      },
      mode_policy: %ModePolicy{
        downgrade_window_ms: 3_000,
        upgrade_window_ms: 30_000,
        impairment_threshold: 0.6,
        recovery_threshold: 0.9,
        path_diversity_minimum: 2
      },
      telemetry_policy: :short_window_aggregates,
      session_recovery_policy: :recommended_tightly_bounded
    }
  end

  def preset!(profile_id) do
    raise ArgumentError,
          "unsupported profile #{inspect(profile_id)}; expected :p_scarce, :p_steady, or :p_opportunistic"
  end
end

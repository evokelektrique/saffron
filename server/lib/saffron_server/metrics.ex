defmodule SaffronServer.Metrics do
  @moduledoc """
  Bounded metrics definition and lifecycle entrypoint.
  """

  use Supervisor

  import Telemetry.Metrics

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec metrics() :: [Telemetry.Metrics.t()]
  def metrics do
    [
      counter("session.setup_attempt",
        event_name: [:saffron_server, :session, :setup_attempt],
        tags: [:profile]
      ),
      counter("session.setup_success",
        event_name: [:saffron_server, :session, :setup_success],
        tags: [:profile]
      ),
      counter("session.setup_failure",
        event_name: [:saffron_server, :session, :setup_failure],
        tags: [:profile]
      ),
      counter("session.session_recovery_attempt",
        event_name: [:saffron_server, :session, :session_recovery_attempt],
        tags: [:profile]
      ),
      counter("session.session_recovery_success",
        event_name: [:saffron_server, :session, :session_recovery_success],
        tags: [:profile]
      ),
      counter("session.session_recovery_failure",
        event_name: [:saffron_server, :session, :session_recovery_failure],
        tags: [:profile]
      ),
      summary("session.lifetime_ms",
        event_name: [:saffron_server, :session, :lifetime],
        measurement: :value,
        unit: :millisecond
      ),
      counter("session.epoch_rollover",
        event_name: [:saffron_server, :session, :epoch_rollover],
        tags: [:profile]
      ),
      counter("session.mode_change",
        event_name: [:saffron_server, :session, :mode_change],
        tags: [:profile, :mode]
      ),
      counter("bootstrap.state_change",
        event_name: [:saffron_server, :bootstrap, :state_change],
        tags: [:state]
      ),
      counter("bootstrap.reload_success",
        event_name: [:saffron_server, :bootstrap, :reload_success],
        tags: [:record_id]
      ),
      counter("bootstrap.reload_failure",
        event_name: [:saffron_server, :bootstrap, :reload_failure],
        tags: [:reason]
      ),
      counter("bootstrap.replacement_decision",
        event_name: [:saffron_server, :bootstrap, :replacement_decision],
        tags: [:action, :reason, :activation_eligible]
      ),
      counter("bootstrap.gateway_candidate_state_change",
        event_name: [:saffron_server, :bootstrap, :gateway_candidate_state_change],
        tags: [:from_state, :to_state, :reason]
      ),
      counter("carrier.parse_reject",
        event_name: [:saffron_server, :carrier, :parse_reject],
        tags: [:reason]
      ),
      counter("path.exchange_attempt",
        event_name: [:saffron_server, :path, :exchange_attempt],
        tags: [:path_id]
      ),
      counter("path.exchange_success",
        event_name: [:saffron_server, :path, :exchange_success],
        tags: [:path_id]
      ),
      counter("path.exchange_timeout",
        event_name: [:saffron_server, :path, :exchange_timeout],
        tags: [:path_id]
      ),
      counter("path.exchange_corrupt",
        event_name: [:saffron_server, :path, :exchange_corrupt],
        tags: [:path_id]
      ),
      summary("path.useful_bytes",
        event_name: [:saffron_server, :path, :useful_bytes],
        measurement: :value,
        unit: :byte,
        tags: [:path_id]
      ),
      summary("path.latency_ms",
        event_name: [:saffron_server, :path, :latency],
        measurement: :value,
        unit: :millisecond,
        tags: [:path_id]
      ),
      counter("path.budget_class_change",
        event_name: [:saffron_server, :path, :budget_class_change],
        tags: [:path_id, :budget_class]
      ),
      counter("path.fallback_activation",
        event_name: [:saffron_server, :mesh, :fallback_activation],
        tags: [:cause]
      ),
      counter("mesh.route_selection",
        event_name: [:saffron_server, :mesh, :route_selection],
        tags: [:shape, :reason]
      ),
      counter("mesh.peer_auth_success",
        event_name: [:saffron_server, :mesh, :peer_auth_success],
        tags: [:role]
      ),
      counter("mesh.peer_auth_failure",
        event_name: [:saffron_server, :mesh, :peer_auth_failure],
        tags: [:role, :reason]
      ),
      summary("path.health_score",
        event_name: [:saffron_server, :path, :health_score],
        measurement: :value,
        tags: [:path_id]
      ),
      counter("transport.fragment_sent",
        event_name: [:saffron_server, :transport, :fragment_sent],
        tags: [:direction]
      ),
      counter("transport.fragment_acked",
        event_name: [:saffron_server, :transport, :fragment_acked],
        tags: [:direction]
      ),
      counter("transport.fragment_retransmit",
        event_name: [:saffron_server, :transport, :fragment_retransmit],
        tags: [:direction]
      ),
      summary("transport.bytes_inflight",
        event_name: [:saffron_server, :transport, :bytes_inflight],
        measurement: :value,
        unit: :byte
      ),
      counter("transport.queue_overflow",
        event_name: [:saffron_server, :transport, :queue_overflow],
        tags: [:queue_class]
      ),
      counter("transport.replay_reject",
        event_name: [:saffron_server, :transport, :replay_reject],
        tags: [:direction]
      ),
      counter("transport.auth_failure",
        event_name: [:saffron_server, :transport, :auth_failure],
        tags: [:phase]
      ),
      counter("quota.denied",
        event_name: [:saffron_server, :quota, :denied],
        tags: [:surface, :reason]
      ),
      counter("stream.open", event_name: [:saffron_server, :stream, :open], tags: [:priority]),
      counter("stream.close", event_name: [:saffron_server, :stream, :close], tags: [:priority]),
      counter("stream.reset", event_name: [:saffron_server, :stream, :reset], tags: [:priority]),
      summary("stream.bytes_sent",
        event_name: [:saffron_server, :stream, :bytes_sent],
        measurement: :value,
        unit: :byte,
        tags: [:priority]
      ),
      summary("stream.bytes_received",
        event_name: [:saffron_server, :stream, :bytes_received],
        measurement: :value,
        unit: :byte,
        tags: [:priority]
      ),
      counter("stream.queue_drop",
        event_name: [:saffron_server, :stream, :queue_drop],
        tags: [:priority]
      ),
      counter("system.exit_request_attempt",
        event_name: [:saffron_server, :exit, :request_attempt],
        tags: [:scheme]
      ),
      counter("system.exit_request_success",
        event_name: [:saffron_server, :exit, :request_success],
        tags: [:scheme]
      ),
      counter("system.exit_request_failure",
        event_name: [:saffron_server, :exit, :request_failure],
        tags: [:reason]
      ),
      counter("system.exit_policy_reject",
        event_name: [:saffron_server, :exit, :policy_reject],
        tags: [:reason, :scheme]
      ),
      counter("system.exit_circuit_state_change",
        event_name: [:saffron_server, :exit, :circuit_state_change],
        tags: [:state, :reason]
      ),
      summary("system.exit_response_bytes",
        event_name: [:saffron_server, :exit, :response_bytes],
        measurement: :value,
        unit: :byte,
        tags: [:scheme]
      ),
      counter("system.exit_binding_cleanup",
        event_name: [:saffron_server, :exit, :binding_cleanup],
        tags: [:reason]
      )
    ]
  end

  @impl true
  def init(_opts) do
    children = [
      {SaffronServer.Metrics.Store, metrics: metrics()}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end

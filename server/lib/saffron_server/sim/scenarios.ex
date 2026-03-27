defmodule SaffronServer.Sim.Scenarios do
  @moduledoc """
  Built-in deterministic scenario catalog for `mix saffron.sim` and regression
  tests.

  These definitions are the supported bounded simulation inputs for the current
  prototype environment.
  """

  alias SaffronServer.Sim.Scenario

  @spec fetch!(atom()) :: Scenario.t()
  def fetch!(id) when is_atom(id) do
    case Map.fetch(definitions(), id) do
      {:ok, scenario} ->
        scenario

      :error ->
        raise ArgumentError, "unknown simulation scenario #{inspect(id)}"
    end
  end

  @spec names() :: [atom()]
  def names do
    definitions() |> Map.keys() |> Enum.sort()
  end

  defp definitions do
    %{
      healthy_owner_exit: %Scenario{
        id: :healthy_owner_exit,
        description: "Healthy owner-exit fallback path",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 80,
        workload: [
          request(0, 1, 320, 180, :interactive),
          request(120, 2, 220, 128, :interactive)
        ],
        impairments: []
      },
      healthy_owner_forwarder_exit: %Scenario{
        id: :healthy_owner_forwarder_exit,
        description: "Healthy owner-forwarder-exit path",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 320, 180, :interactive),
          request(160, 2, 260, 160, :interactive)
        ],
        impairments: []
      },
      intermittent_loss: %Scenario{
        id: :intermittent_loss,
        description: "Loss burst causes retransmit and temporary degradation",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 360, 120, :interactive),
          request(120, 2, 420, 120, :interactive),
          request(240, 3, 180, 96, :interactive)
        ],
        impairments: [
          %{at_ms: 40, type: :loss_rate, value: 0.55},
          %{at_ms: 260, type: :loss_rate, value: 0.0}
        ]
      },
      delay_burst: %Scenario{
        id: :delay_burst,
        description: "Delay burst degrades and then recovers",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 100,
        workload: [
          request(0, 1, 320, 120, :interactive),
          request(140, 2, 320, 120, :interactive),
          request(280, 3, 320, 120, :interactive)
        ],
        impairments: [
          %{at_ms: 40, type: :extra_delay_ms, value: 900},
          %{at_ms: 260, type: :extra_delay_ms, value: 0}
        ]
      },
      resolver_churn: %Scenario{
        id: :resolver_churn,
        description: "Resolver churn delays owner request opportunities",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b2,
        base_latency_ms: 90,
        workload: [
          request(0, 1, 180, 96, :interactive),
          request(100, 2, 180, 96, :interactive),
          request(200, 3, 180, 96, :interactive)
        ],
        impairments: [
          %{at_ms: 50, type: :resolver_churn_rate, value: 0.65},
          %{at_ms: 240, type: :resolver_churn_rate, value: 0.0}
        ]
      },
      budget_downgrade: %Scenario{
        id: :budget_downgrade,
        description: "Budget downgrade forces smaller fragments and background drop",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 80,
        workload: [
          request(0, 1, 500, 160, :interactive),
          request(120, 2, 700, 160, :background),
          request(240, 3, 220, 96, :interactive)
        ],
        impairments: [
          %{at_ms: 90, type: :budget_class, value: :b1},
          %{at_ms: 260, type: :budget_class, value: :b2}
        ]
      },
      forwarder_failure_fallback: %Scenario{
        id: :forwarder_failure_fallback,
        description: "Forwarder failure triggers owner-exit fallback",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 280, 120, :interactive),
          request(140, 2, 280, 120, :interactive),
          request(280, 3, 280, 120, :interactive)
        ],
        impairments: [
          %{at_ms: 120, type: :forwarder_up, value: false}
        ]
      },
      forwarder_failure_return: %Scenario{
        id: :forwarder_failure_return,
        description: "Forwarder failure falls back and then returns to the preferred route",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 280, 120, :interactive),
          request(160, 2, 280, 120, :interactive),
          request(320, 3, 280, 120, :interactive)
        ],
        impairments: [
          %{at_ms: 120, type: :forwarder_up, value: false},
          %{at_ms: 260, type: :forwarder_up, value: true}
        ]
      },
      exit_failure: %Scenario{
        id: :exit_failure,
        description: "Exit failure yields bounded failed exchanges",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 240, 120, :interactive),
          request(160, 2, 240, 120, :interactive)
        ],
        impairments: [
          %{at_ms: 80, type: :exit_up, value: false}
        ]
      },
      exit_failure_recovery_return: %Scenario{
        id: :exit_failure_recovery_return,
        description: "Exit failure forces unavailability before preferred route recovery",
        topology: :owner_forwarder_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 110,
        workload: [
          request(0, 1, 240, 120, :interactive),
          request(180, 2, 240, 120, :interactive),
          request(340, 3, 240, 120, :interactive)
        ],
        impairments: [
          %{at_ms: 80, type: :exit_up, value: false},
          %{at_ms: 260, type: :exit_up, value: true}
        ]
      },
      bootstrap_expiry: %Scenario{
        id: :bootstrap_expiry,
        description: "Bootstrap expiry retires candidates and blocks later requests",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 80,
        workload: [
          request(0, 1, 320, 180, :interactive),
          request(220, 2, 220, 128, :interactive)
        ],
        impairments: [
          %{at_ms: 120, type: :bootstrap_expire}
        ]
      },
      bootstrap_replacement: %Scenario{
        id: :bootstrap_replacement,
        description: "Bootstrap replacement rotates the active gateway set",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 80,
        workload: [
          request(0, 1, 320, 180, :interactive),
          request(220, 2, 220, 128, :interactive)
        ],
        impairments: [
          %{
            at_ms: 120,
            type: :bootstrap_replace,
            record_id: "sim-bootstrap-b",
            gateway_ids: ["gw-c", "gw-d"],
            gateway_priority_list: ["gw-c", "gw-d"],
            issued_at_offset: 120
          }
        ]
      },
      gateway_retirement: %Scenario{
        id: :gateway_retirement,
        description:
          "Gateway retirement is modeled as bootstrap replacement with one candidate removed",
        topology: :owner_exit,
        auth_mode: :active_first,
        base_budget_class: :b3,
        base_latency_ms: 80,
        workload: [
          request(0, 1, 320, 180, :interactive),
          request(220, 2, 220, 128, :interactive)
        ],
        impairments: [
          %{
            at_ms: 120,
            type: :gateway_retire,
            gateway_id: "gw-a",
            record_id: "sim-bootstrap-c",
            issued_at_offset: 180
          }
        ]
      },
      session_recovery_success: %Scenario{
        id: :session_recovery_success,
        description: "Session recovery succeeds after degradation",
        topology: :owner_exit,
        auth_mode: :recovery_smoke_success,
        base_budget_class: :b2,
        base_latency_ms: 90,
        workload: [
          request(180, 1, 180, 96, :interactive)
        ],
        impairments: [
          %{at_ms: 20, type: :force_degraded, value: true},
          %{at_ms: 80, type: :session_recovery, value: :success}
        ]
      },
      session_recovery_failure: %Scenario{
        id: :session_recovery_failure,
        description: "Session recovery fails after degradation",
        topology: :owner_exit,
        auth_mode: :recovery_smoke_failure,
        base_budget_class: :b2,
        base_latency_ms: 90,
        workload: [
          request(180, 1, 180, 96, :interactive)
        ],
        impairments: [
          %{at_ms: 20, type: :force_degraded, value: true},
          %{at_ms: 80, type: :session_recovery, value: :failure}
        ]
      }
    }
  end

  defp request(at_ms, id, request_bytes, response_bytes, priority) do
    %{
      at_ms: at_ms,
      request_id: id,
      request_bytes: request_bytes,
      response_bytes: response_bytes,
      priority: priority
    }
  end
end

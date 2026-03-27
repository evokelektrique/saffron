defmodule SaffronServer.Sim.Runner do
  @moduledoc false

  alias SaffronServer.Bootstrap
  alias SaffronServer.Config
  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.FragmentBudget
  alias SaffronServer.Core.StateMachine.Gateway, as: GatewayStateMachine
  alias SaffronServer.Gateway.Selection
  alias SaffronServer.Sim.{EventQueue, Scenario}

  @spec run(Scenario.t(), Profile.t(), keyword()) :: map()
  def run(%Scenario{} = scenario, %Profile{} = profile, opts) do
    seed = Keyword.get(opts, :seed, 1)
    trace? = Keyword.get(opts, :trace, false)
    rng = :rand.seed_s(:exsss, {seed, seed + 101, seed + 202})

    state =
      %{
        scenario: scenario,
        profile: profile,
        seed: seed,
        rng: rng,
        trace_enabled?: trace?,
        now_ms: 0,
        queue: EventQueue.new(),
        trace: [],
        metrics: [],
        bootstrap_template: nil,
        bootstrap_signing: nil,
        bootstrap: nil,
        topology: scenario.topology,
        current_route: scenario.topology,
        fallback_activated?: false,
        gateway_state: :active,
        bootstrap_state: :active,
        bootstrap_record_id: nil,
        selected_gateway_id: nil,
        selection_state: nil,
        mode: profile.default_mode,
        budget_class: scenario.base_budget_class,
        resolver_churn_rate: 0.0,
        extra_delay_ms: 0,
        loss_rate: 0.0,
        forwarder_up?: scenario.topology == :owner_forwarder_exit,
        exit_up?: true,
        health_score: 1.0,
        consecutive_successes: 0,
        consecutive_failures: 0,
        requests_attempted: 0,
        requests_succeeded: 0,
        requests_failed: 0,
        retransmits: 0,
        route_changes: 0,
        recovery_outcome: nil,
        run_status: :completed
      }
      |> schedule_initial_events()
      |> initialize_policy_state()
      |> record_setup()
      |> record_path_health()
      |> run_loop()
      |> finalize()

    %{
      scenario_id: scenario.id,
      profile_id: profile.id,
      seed: seed,
      summary: build_summary(state),
      metrics: Enum.reverse(state.metrics),
      trace: Enum.reverse(state.trace)
    }
  end

  defp schedule_initial_events(state) do
    queue =
      Enum.reduce(state.scenario.workload, state.queue, fn request, queue ->
        EventQueue.push(queue, request.at_ms, :request, request)
      end)

    queue =
      Enum.reduce(state.scenario.impairments, queue, fn impairment, queue ->
        EventQueue.push(queue, impairment.at_ms, :impairment, impairment)
      end)

    %{state | queue: queue}
  end

  defp record_setup(state) do
    state
    |> metric("session.setup_attempt", "session", 1, "count", %{profile: state.profile.id})
    |> metric("session.setup_success", "session", 1, "count", %{profile: state.profile.id})
    |> trace("session", "setup_success", %{
      gateway_state: :active,
      bootstrap_record_id: state.bootstrap_record_id,
      selected_gateway_id: state.selected_gateway_id
    })
  end

  defp run_loop(state) do
    case EventQueue.pop(state.queue) do
      :empty ->
        state

      {:ok, event, queue} ->
        state =
          state
          |> Map.put(:queue, queue)
          |> Map.put(:now_ms, event.at_ms)
          |> handle_event(event)

        run_loop(state)
    end
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :loss_rate, value: value}}) do
    state
    |> Map.put(:loss_rate, value)
    |> trace("sim", "loss_rate", %{value: value})
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :extra_delay_ms, value: value}}) do
    state
    |> Map.put(:extra_delay_ms, value)
    |> trace("sim", "extra_delay_ms", %{value: value})
  end

  defp handle_event(
         state,
         %{type: :impairment, data: %{type: :resolver_churn_rate, value: value}}
       ) do
    state
    |> Map.put(:resolver_churn_rate, value)
    |> trace("sim", "resolver_churn_rate", %{value: value})
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :budget_class, value: value}}) do
    state
    |> put_budget_class(value, "scenario_injected")
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :forwarder_up, value: value}}) do
    state
    |> Map.put(:forwarder_up?, value)
    |> maybe_refresh_route("forwarder_change")
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :exit_up, value: value}}) do
    state
    |> Map.put(:exit_up?, value)
    |> maybe_refresh_route("exit_change")
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :bootstrap_expire}}) do
    expire_bootstrap(state)
  end

  defp handle_event(
         state,
         %{type: :impairment, data: %{type: :bootstrap_replace} = impairment}
       ) do
    apply_bootstrap_replacement(state, impairment)
  end

  defp handle_event(
         state,
         %{type: :impairment, data: %{type: :gateway_retire, gateway_id: gateway_id} = impairment}
       ) do
    current_gateway_ids =
      state.bootstrap.payload.gateway_list
      |> Enum.map(& &1.gateway_id)
      |> Enum.reject(&(&1 == gateway_id))

    replacement =
      impairment
      |> Map.put(:type, :bootstrap_replace)
      |> Map.put(:gateway_ids, current_gateway_ids)
      |> Map.put_new(:gateway_priority_list, current_gateway_ids)

    apply_bootstrap_replacement(state, replacement)
    |> trace("bootstrap", "gateway_retired", %{gateway_id: gateway_id})
  end

  defp handle_event(state, %{type: :impairment, data: %{type: :force_degraded}}) do
    state
    |> enter_degraded("forced")
  end

  defp handle_event(
         state,
         %{type: :impairment, data: %{type: :session_recovery, value: :success}}
       ) do
    state
    |> metric("session.session_recovery_attempt", "session", 1, "count", %{
      profile: state.profile.id
    })
    |> metric("session.session_recovery_success", "session", 1, "count", %{
      profile: state.profile.id
    })
    |> Map.put(:recovery_outcome, :success)
    |> Map.put(:gateway_state, :active)
    |> maybe_restore_mode()
    |> trace("session", "recovery_success", %{})
  end

  defp handle_event(
         state,
         %{type: :impairment, data: %{type: :session_recovery, value: :failure}}
       ) do
    state
    |> metric("session.session_recovery_attempt", "session", 1, "count", %{
      profile: state.profile.id
    })
    |> metric("session.session_recovery_failure", "session", 1, "count", %{
      profile: state.profile.id
    })
    |> Map.put(:recovery_outcome, :failure)
    |> Map.put(:run_status, :completed_with_failures)
    |> trace("session", "recovery_failure", %{})
  end

  defp handle_event(state, %{type: :request, data: request}) do
    simulate_request(state, request)
  end

  defp simulate_request(state, request) do
    state = sync_selected_gateway(state)

    state =
      state
      |> Map.update!(:requests_attempted, &(&1 + 1))
      |> trace("workload", "request_start", %{
        request_id: request.request_id,
        priority: request.priority
      })
      |> metric("stream.open", "stream", 1, "count", %{priority: request.priority})
      |> metric("stream.bytes_received", "stream", request.request_bytes, "bytes", %{
        priority: request.priority
      })

    route = choose_route(state)
    queue_pressure = queue_pressure(state, request.priority)
    fragment_budget = fragment_budget(state, queue_pressure)

    cond do
      route == :unavailable ->
        state
        |> trace("mesh", "route_unavailable", %{request_id: request.request_id})
        |> register_failure("unavailable", request.priority)

      fragment_budget == 0 or
          (request.priority == :background and state.budget_class in [:b0, :b1]) ->
        state
        |> metric("transport.queue_overflow", "carrier", 1, "count", %{
          queue_class: request.priority
        })
        |> metric("stream.queue_drop", "stream", 1, "count", %{priority: request.priority})
        |> metric("stream.reset", "stream", 1, "count", %{priority: request.priority})
        |> trace("scheduler", "queue_drop", %{
          request_id: request.request_id,
          priority: request.priority
        })
        |> register_failure("queue_drop", request.priority)

      true ->
        fragment_count = div(request.request_bytes + fragment_budget - 1, fragment_budget)

        state =
          state
          |> metric("transport.fragment_sent", "carrier", fragment_count, "count", %{
            direction: :forward
          })
          |> metric(
            "transport.bytes_inflight",
            "carrier",
            fragment_count * fragment_budget,
            "bytes",
            %{}
          )
          |> trace("mesh", "route_selected", %{request_id: request.request_id, route: route})

        case retries_needed(state, request) do
          {:failure, state} ->
            state
            |> metric("path.exchange_attempt", "path", 1, "count", %{path_id: route})
            |> register_failure("timeout", request.priority)

          {:ok, retries, state} ->
            retransmits = max(retries - 1, 0)
            latency_ms = latency_ms(state, retries)

            state
            |> metric("path.exchange_attempt", "path", retries, "count", %{path_id: route})
            |> maybe_emit_retransmits(retransmits)
            |> metric("path.exchange_success", "path", 1, "count", %{path_id: route})
            |> metric("path.useful_bytes", "path", request.response_bytes, "bytes", %{
              path_id: route
            })
            |> metric("path.latency_ms", "path", latency_ms, "ms", %{path_id: route})
            |> metric("transport.fragment_acked", "carrier", fragment_count, "count", %{
              direction: :forward
            })
            |> metric("stream.bytes_sent", "stream", request.response_bytes, "bytes", %{
              priority: request.priority
            })
            |> metric("stream.close", "stream", 1, "count", %{priority: request.priority})
            |> register_success(route, request.priority)
        end
    end
  end

  defp choose_route(%{bootstrap_state: bootstrap_state, selected_gateway_id: gateway_id})
       when bootstrap_state != :active or is_nil(gateway_id),
       do: :unavailable

  defp choose_route(%{topology: :owner_exit, exit_up?: true}), do: :owner_exit

  defp choose_route(%{topology: :owner_forwarder_exit, forwarder_up?: true, exit_up?: true}),
    do: :owner_forwarder_exit

  defp choose_route(%{
         topology: :owner_forwarder_exit,
         forwarder_up?: false,
         exit_up?: true,
         fallback_activated?: fallback?
       }) do
    if fallback?, do: :owner_exit, else: :owner_exit
  end

  defp choose_route(_state), do: :unavailable

  defp queue_pressure(state, priority) do
    cond do
      priority == :background and state.mode == :scarce ->
        :high

      state.loss_rate >= 0.3 or state.extra_delay_ms >= state.profile.timers.rto_max_ms ->
        :high

      state.loss_rate >= 0.1 or
          state.extra_delay_ms >= div(state.profile.timers.rto_initial_ms, 2) ->
        :normal

      true ->
        :low
    end
  end

  defp fragment_budget(state, queue_pressure) do
    FragmentBudget.choose_fragment_budget(
      state.budget_class,
      state.mode,
      queue_pressure,
      state.consecutive_failures > 0,
      1_400
    )
  end

  defp retries_needed(state, request) do
    retry_budget = max(state.profile.retries.data_budget, 1)

    do_attempt_request(state, request, retry_budget, 1)
  end

  defp do_attempt_request(state, _request, retry_budget, attempt) when attempt > retry_budget do
    {:failure, state}
  end

  defp do_attempt_request(state, request, retry_budget, attempt) do
    {churn_hit?, state} = roll(state, state.resolver_churn_rate)
    {loss_hit?, state} = roll(state, state.loss_rate)

    cond do
      not state.exit_up? ->
        {:failure, state}

      churn_hit? ->
        do_attempt_request(state, request, retry_budget, attempt + 1)

      state.extra_delay_ms >= state.profile.timers.rto_max_ms ->
        do_attempt_request(state, request, retry_budget, attempt + 1)

      loss_hit? ->
        do_attempt_request(state, request, retry_budget, attempt + 1)

      true ->
        {:ok, attempt, state}
    end
  end

  defp latency_ms(state, retries) do
    jitter = rem(state.seed * 31 + retries * 17 + state.now_ms, 25)
    state.scenario.base_latency_ms + state.extra_delay_ms + jitter + (retries - 1) * 100
  end

  defp maybe_emit_retransmits(state, 0), do: state

  defp maybe_emit_retransmits(state, retransmits) do
    state
    |> Map.update!(:retransmits, &(&1 + retransmits))
    |> metric("transport.fragment_retransmit", "carrier", retransmits, "count", %{
      direction: :forward
    })
  end

  defp register_success(state, route, priority) do
    state
    |> Map.update!(:requests_succeeded, &(&1 + 1))
    |> Map.put(:consecutive_successes, state.consecutive_successes + 1)
    |> Map.put(:consecutive_failures, 0)
    |> Map.put(:current_route, route)
    |> maybe_mark_fallback(route)
    |> maybe_upgrade_budget()
    |> maybe_restore_gateway()
    |> maybe_report_selected_gateway_success()
    |> adjust_health(0.08)
    |> trace("workload", "request_success", %{route: route, priority: priority})
  end

  defp register_failure(state, reason, priority) do
    state
    |> Map.update!(:requests_failed, &(&1 + 1))
    |> Map.put(:consecutive_failures, state.consecutive_failures + 1)
    |> Map.put(:consecutive_successes, 0)
    |> Map.put(:run_status, :completed_with_failures)
    |> metric("path.exchange_timeout", "path", 1, "count", %{
      path_id: state.current_route || :unknown
    })
    |> trace("workload", "request_failure", %{reason: reason, priority: priority})
    |> maybe_downgrade_budget()
    |> enter_degraded(reason)
    |> maybe_report_selected_gateway_failure()
    |> adjust_health(-0.2)
  end

  defp maybe_mark_fallback(state, :owner_exit) when state.topology == :owner_forwarder_exit do
    if state.fallback_activated? do
      state
    else
      state
      |> Map.put(:fallback_activated?, true)
      |> Map.update!(:route_changes, &(&1 + 1))
      |> trace("mesh", "fallback_activated", %{route: :owner_exit})
    end
  end

  defp maybe_mark_fallback(state, _route), do: state

  defp maybe_downgrade_budget(state) do
    if state.consecutive_failures + 1 >= 2 do
      next = FragmentBudget.downgrade(state.budget_class)
      put_budget_class(state, next, "failure")
    else
      state
    end
  end

  defp maybe_upgrade_budget(state) do
    if state.consecutive_successes + 1 >= 2 do
      target = desired_budget_class(state.profile.default_mode)
      next = FragmentBudget.upgrade(state.budget_class)

      if next in upgrade_candidates_until(target) do
        put_budget_class(state, next, "recovery")
      else
        state
      end
    else
      state
    end
  end

  defp put_budget_class(state, value, reason) do
    if value == state.budget_class do
      state
    else
      state
      |> Map.put(:budget_class, value)
      |> metric("path.budget_class_change", "path", 1, "class", %{
        path_id: state.current_route || state.topology,
        budget_class: value
      })
      |> trace("path", "budget_class_change", %{budget_class: value, reason: reason})
    end
  end

  defp enter_degraded(state, reason) do
    if state.gateway_state == :active do
      {:ok, transition} = GatewayStateMachine.transition(:active, :repeated_path_starvation, %{})

      state
      |> Map.put(:gateway_state, transition.to)
      |> maybe_downgrade_mode()
      |> trace("session", "gateway_degraded", %{reason: reason})
    else
      state
    end
  end

  defp maybe_restore_gateway(state) do
    if state.gateway_state == :degraded and state.consecutive_successes + 1 >= 2 do
      {:ok, transition} =
        GatewayStateMachine.transition(:degraded, :healthy_request_opportunities_return, %{})

      state
      |> Map.put(:gateway_state, transition.to)
      |> maybe_restore_mode()
      |> trace("session", "gateway_restored", %{})
    else
      state
    end
  end

  defp maybe_downgrade_mode(state) do
    next_mode =
      case state.mode do
        :opportunistic -> :steady
        :steady -> :scarce
        :scarce -> :scarce
      end

    put_mode(state, next_mode, "degraded")
  end

  defp maybe_restore_mode(state) do
    desired = state.profile.default_mode

    next_mode =
      case {state.mode, desired} do
        {:scarce, :steady} -> :steady
        {:scarce, :opportunistic} -> :steady
        {:steady, :opportunistic} -> :opportunistic
        _ -> state.mode
      end

    put_mode(state, next_mode, "recovery")
  end

  defp put_mode(state, mode, _reason) when mode == state.mode, do: state

  defp put_mode(state, mode, _reason) do
    state
    |> Map.put(:mode, mode)
    |> metric("session.mode_change", "session", 1, "count", %{
      profile: state.profile.id,
      mode: mode
    })
    |> trace("session", "mode_change", %{mode: mode})
  end

  defp maybe_refresh_route(state, reason) do
    route = choose_route(state)

    if route != state.current_route do
      previous_route = state.current_route

      state =
        state
        |> Map.put(:current_route, route)
        |> Map.update!(:route_changes, &(&1 + 1))
        |> trace("mesh", "route_change", %{from: previous_route, route: route, reason: reason})
        |> maybe_trace_route_transition(previous_route, route, reason)

      maybe_mark_fallback(state, route)
    else
      state
    end
  end

  defp adjust_health(state, delta) do
    health = Float.round(min(max(state.health_score + delta, 0.0), 1.0), 3)
    state |> Map.put(:health_score, health) |> record_path_health()
  end

  defp record_path_health(state) do
    metric(state, "path.health_score", "path", state.health_score, "ratio", %{
      path_id: state.current_route || state.topology
    })
  end

  defp metric(state, metric_name, scope, value, unit, labels) do
    record = %{
      metric_name: metric_name,
      scope: scope,
      timestamp: state.now_ms,
      value: value,
      unit: unit,
      labels: labels
    }

    %{state | metrics: [record | state.metrics]}
  end

  defp trace(state, _component, _event, _labels) when not state.trace_enabled?, do: state

  defp trace(state, component, event, labels) do
    entry = %{
      timestamp: state.now_ms,
      scenario_id: state.scenario.id,
      profile_id: state.profile.id,
      component: component,
      event: event,
      labels: labels
    }

    %{state | trace: [entry | state.trace]}
  end

  defp roll(state, probability) when probability <= 0.0, do: {false, state}
  defp roll(state, probability) when probability >= 1.0, do: {true, state}

  defp roll(state, probability) do
    {value, rng} = :rand.uniform_s(state.rng)
    {value <= probability, %{state | rng: rng}}
  end

  defp finalize(state) do
    lifetime = max(state.now_ms, 1)

    state
    |> metric("session.lifetime_ms", "session", lifetime, "ms", %{profile: state.profile.id})
  end

  defp build_summary(state) do
    %{
      scenario_id: state.scenario.id,
      profile_id: state.profile.id,
      seed: state.seed,
      run_status: state.run_status,
      gateway_state: state.gateway_state,
      bootstrap_state: state.bootstrap_state,
      bootstrap_record_id: state.bootstrap_record_id,
      selected_gateway_id: state.selected_gateway_id,
      mode: state.mode,
      topology: state.topology,
      current_route: state.current_route,
      fallback_activated: state.fallback_activated?,
      budget_class: state.budget_class,
      health_score: state.health_score,
      requests_attempted: state.requests_attempted,
      requests_succeeded: state.requests_succeeded,
      requests_failed: state.requests_failed,
      retransmits: state.retransmits,
      route_changes: state.route_changes,
      recovery_outcome: state.recovery_outcome,
      simulated_duration_ms: state.now_ms
    }
  end

  defp desired_budget_class(:scarce), do: :b1
  defp desired_budget_class(:steady), do: :b3
  defp desired_budget_class(:opportunistic), do: :b4

  defp upgrade_candidates_until(:b1), do: [:b0, :b1]
  defp upgrade_candidates_until(:b3), do: [:b0, :b1, :b2, :b3]
  defp upgrade_candidates_until(:b4), do: [:b0, :b1, :b2, :b3, :b4]

  defp initialize_policy_state(state) do
    runtime = Config.current()
    template = runtime.bootstrap.canonical_bytes |> Jason.decode!() |> strip_signature_values()

    bootstrap_signing = %{
      issuer_seed: Map.fetch!(runtime.gateway.opts, :issuer_seed),
      issuer_signer_id: runtime.bootstrap.envelope.bootstrap_issuer_id,
      issuer_key_id: Map.fetch!(runtime.gateway.opts, :issuer_key_id)
    }

    bootstrap =
      build_sim_bootstrap(template, bootstrap_signing,
        record_id: "sim-bootstrap-a",
        issued_at: runtime.bootstrap.envelope.issued_at,
        not_after: runtime.bootstrap.envelope.not_after,
        gateway_ids: ["gw-a", "gw-b"]
      )

    selection_state = Selection.new(bootstrap)

    state
    |> Map.put(:bootstrap_template, template)
    |> Map.put(:bootstrap_signing, bootstrap_signing)
    |> Map.put(:bootstrap, bootstrap)
    |> Map.put(:bootstrap_state, :active)
    |> Map.put(:bootstrap_record_id, bootstrap.envelope.record_id)
    |> Map.put(:selection_state, selection_state)
    |> sync_selected_gateway()
  end

  defp expire_bootstrap(state) do
    selection_state = Selection.mark_state(state.selection_state, :stale)

    state
    |> Map.put(:bootstrap_state, :stale)
    |> Map.put(:selection_state, selection_state)
    |> sync_selected_gateway()
    |> maybe_refresh_route("bootstrap_expire")
    |> metric("bootstrap.state_change", "bootstrap", 1, "count", %{state: :stale})
    |> trace("bootstrap", "bootstrap_expired", %{record_id: state.bootstrap_record_id})
  end

  defp apply_bootstrap_replacement(state, impairment) do
    current_ids = Enum.map(state.bootstrap.payload.gateway_list, & &1.gateway_id)
    gateway_ids = Map.get(impairment, :gateway_ids, current_ids)
    priority_list = Map.get(impairment, :gateway_priority_list, gateway_ids)
    record_id = Map.get(impairment, :record_id, "sim-bootstrap-replacement")
    issued_at = state.bootstrap.envelope.issued_at + Map.get(impairment, :issued_at_offset, 60)
    not_after = state.bootstrap.envelope.not_after + Map.get(impairment, :issued_at_offset, 60)

    bootstrap =
      build_sim_bootstrap(state.bootstrap_template, state.bootstrap_signing,
        record_id: record_id,
        issued_at: issued_at,
        not_after: not_after,
        gateway_ids: gateway_ids,
        gateway_priority_list: priority_list
      )

    retired_gateway_ids = current_ids -- gateway_ids

    selection_state =
      Selection.apply_bootstrap_to_state(state.selection_state, bootstrap, state: :active)

    state
    |> Map.put(:bootstrap, bootstrap)
    |> Map.put(:bootstrap_state, :active)
    |> Map.put(:bootstrap_record_id, bootstrap.envelope.record_id)
    |> Map.put(:selection_state, selection_state)
    |> sync_selected_gateway()
    |> maybe_refresh_route("bootstrap_replace")
    |> metric("bootstrap.state_change", "bootstrap", 1, "count", %{state: :active})
    |> metric("bootstrap.replacement_decision", "bootstrap", 1, "count", %{
      action: :activated,
      reason: :scenario_injected,
      activation_eligible: true
    })
    |> trace("bootstrap", "bootstrap_replaced", %{
      record_id: bootstrap.envelope.record_id,
      retired_gateway_ids: retired_gateway_ids
    })
  end

  defp maybe_report_selected_gateway_success(%{selected_gateway_id: nil} = state), do: state

  defp maybe_report_selected_gateway_success(state) do
    selection_state =
      Selection.report_success(state.selection_state, state.selected_gateway_id,
        now_ms: state.now_ms
      )

    %{state | selection_state: selection_state}
    |> sync_selected_gateway()
  end

  defp maybe_report_selected_gateway_failure(%{selected_gateway_id: nil} = state), do: state

  defp maybe_report_selected_gateway_failure(state) do
    selection_state =
      Selection.report_failure(state.selection_state, state.selected_gateway_id,
        now_ms: state.now_ms
      )

    %{state | selection_state: selection_state}
    |> sync_selected_gateway()
  end

  defp sync_selected_gateway(%{selection_state: nil} = state), do: state

  defp sync_selected_gateway(state) do
    selected_gateway_id =
      case Selection.select_candidate(state.selection_state,
             allow_remote: true,
             path_family: "dns-ingress",
             now_ms: state.now_ms
           ) do
        {:ok, candidate} -> candidate.gateway_id
        _ -> nil
      end

    %{state | selected_gateway_id: selected_gateway_id}
  end

  defp maybe_trace_route_transition(state, previous_route, route, reason) do
    cond do
      previous_route == :owner_forwarder_exit and route == :owner_exit ->
        trace(state, "mesh", "route_repair", %{from: previous_route, route: route, reason: reason})

      previous_route in [:owner_exit, :unavailable] and route == :owner_forwarder_exit ->
        trace(state, "mesh", "route_return", %{from: previous_route, route: route, reason: reason})

      previous_route == :unavailable and route == :owner_exit ->
        trace(state, "mesh", "route_return", %{from: previous_route, route: route, reason: reason})

      true ->
        state
    end
  end

  defp build_sim_bootstrap(template, signing, opts) do
    record =
      template
      |> put_in(["envelope", "record_id"], Keyword.fetch!(opts, :record_id))
      |> put_in(["envelope", "issued_at"], Keyword.fetch!(opts, :issued_at))
      |> put_in(["envelope", "not_before"], Keyword.fetch!(opts, :issued_at))
      |> put_in(["envelope", "not_after"], Keyword.fetch!(opts, :not_after))
      |> put_in(
        ["payload", "gateway_list"],
        gateway_records(
          Map.fetch!(template["payload"], "service_id"),
          Keyword.fetch!(opts, :gateway_ids)
        )
      )
      |> put_in(
        ["payload", "gateway_priority_list"],
        Keyword.get(opts, :gateway_priority_list, Keyword.fetch!(opts, :gateway_ids))
      )

    Bootstrap.from_source!(record,
      issuer_seed: signing.issuer_seed,
      issuer_signer_id: signing.issuer_signer_id,
      issuer_key_id: signing.issuer_key_id,
      now_unix: Keyword.fetch!(opts, :issued_at) + 1
    )
  end

  defp gateway_records(service_id, gateway_ids) do
    gateway_ids
    |> Enum.with_index(1)
    |> Enum.map(fn {gateway_id, priority_class} ->
      %{
        "gateway_id" => gateway_id,
        "service_id" => service_id,
        "path_family_set" => ["dns-ingress"],
        "priority_class" => priority_class,
        "validity_hint" => "current",
        "replacement_group" => "sim-gateway-group"
      }
    end)
  end

  defp strip_signature_values(%{"signatures" => signatures} = record) do
    Map.put(
      record,
      "signatures",
      Enum.map(signatures, &Map.drop(&1, ["signature_value", "signature_value_hex"]))
    )
  end
end

defmodule SaffronServer.Exit.Coordinator do
  @moduledoc """
  Real exit subsystem for bounded HTTP egress and reverse-path mesh slicing.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.{AckRangeSet, Crypto, MeshChunk, Reassembly, ReplayWindow}

  alias SaffronServer.Exit.{
    Binding,
    EgressRequest,
    EgressResponse,
    HttpRequest,
    HttpResponse,
    Policy
  }

  alias SaffronServer.Mesh.{Coordinator, Inflight, InternalPayload, RouteContext, RouteInstall}

  @task_supervisor SaffronServer.Exit.TaskSupervisor

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec install_route(RouteInstall.t()) :: :ok
  def install_route(%RouteInstall{} = install) do
    GenServer.call(__MODULE__, {:install_route, install})
  end

  @spec handle_chunk(binary()) :: :ok
  def handle_chunk(packet) when is_binary(packet) do
    GenServer.cast(__MODULE__, {:chunk, packet})
  end

  @spec handle_ack(:forward | :reverse, MeshChunk.Acknowledgement.t()) :: :ok
  def handle_ack(direction, acknowledgement) do
    GenServer.cast(__MODULE__, {:ack, direction, acknowledgement})
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @impl true
  def init(%Service{} = service) do
    max_bindings = Map.get(service.opts, :max_active_bindings, 128)
    max_request_bytes = Map.get(service.opts, :max_request_bytes, 16_384)

    {:ok,
     %{
       service: service,
       phase: :http_exit,
       started_at_ms: System.monotonic_time(:millisecond),
       routes: %{},
       windows: %{},
       reassembly:
         Reassembly.new(max_groups: max_bindings, max_bytes: max_bindings * max_request_bytes),
       bindings: %{},
       task_refs: %{},
       reverse_sequences: %{},
       reverse_fragment_ids: %{},
       inflight: %{},
       circuit: %{state: :closed, consecutive_failures: 0, open_until_ms: nil}
     }}
  end

  @impl true
  def handle_call({:install_route, %RouteInstall{} = install}, _from, state) do
    route = %RouteContext{
      route_id: install.route_id,
      session_ref: 0,
      owner_id_ref: install.owner_id_ref,
      forwarder_id_ref: install.forwarder_id_ref,
      exit_id_ref: install.exit_id_ref,
      hop_count: install.hop_count,
      route_secret: install.route_secret,
      created_at_ms: System.monotonic_time(:millisecond),
      fallback?: install.forwarder_id_ref == nil
    }

    {:reply, :ok, %{state | routes: Map.put(state.routes, route.route_id, route)}}
  end

  def handle_call(:status, _from, state) do
    inflight =
      state.inflight
      |> Enum.map(fn {route_id, inflight} -> {route_id, map_size(inflight)} end)
      |> Enum.into(%{})

    bindings =
      Enum.frequencies_by(state.bindings, fn {_key, binding} -> binding.phase end)

    {:reply,
     %{
       phase: state.phase,
       routes: map_size(state.routes),
       bindings: bindings,
       active_tasks: map_size(state.task_refs),
       inflight: inflight,
       circuit: state.circuit
     }, state}
  end

  @impl true
  def handle_cast({:chunk, packet}, state) do
    {:noreply, receive_forward_chunk(state, packet)}
  end

  def handle_cast({:ack, :reverse, %MeshChunk.Acknowledgement{} = acknowledgement}, state) do
    {:noreply, acknowledge_reverse(state, acknowledgement)}
  end

  def handle_cast({:ack, _direction, _acknowledgement}, state) do
    {:noreply, state}
  end

  @impl true
  def handle_info({:binding_timeout, binding_key}, state) do
    {:noreply, timeout_binding(state, binding_key)}
  end

  def handle_info({:retry_reverse, route_id, mesh_sequence}, state) do
    case get_in(state.inflight, [route_id, mesh_sequence]) do
      %Inflight{} = inflight ->
        {:noreply, retry_reverse(state, inflight)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({ref, result}, state) when is_reference(ref) do
    {:noreply, handle_task_result(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) when is_reference(ref) do
    {:noreply, handle_task_down(state, ref, reason)}
  end

  defp receive_forward_chunk(state, packet) do
    with {:ok, header, _rest} <- MeshChunk.decode_header(packet),
         %RouteContext{} = route <- Map.get(state.routes, header.route_id),
         expected_hop_index <- route.hop_count - 1,
         true <- MeshChunk.valid_for_hop?(header, expected_hop_index),
         {:ok, window} <- accept_window(state, route.route_id, :forward, header.mesh_sequence),
         key <- Crypto.mesh_hop_key(route.route_secret, header.hop_index),
         nonce <-
           Crypto.mesh_hop_nonce(route.route_secret, header.hop_index, header.mesh_sequence),
         {:ok, chunk} <- MeshChunk.decrypt(packet, key, nonce),
         {:ok, %InternalPayload.Data{} = payload} <-
           InternalPayload.decode(chunk.body.payload_bytes) do
      state = put_window(state, route.route_id, :forward, window)
      send_ack(route, :forward, header.mesh_sequence)

      binding_key = {route.route_id, chunk.body.mesh_fragment_id}

      case Map.get(state.bindings, binding_key) do
        %Binding{phase: phase} when phase in [:requesting, :responding, :completed] ->
          state

        _binding ->
          accept_forward_payload(state, route, payload, chunk.body, binding_key)
      end
    else
      _ -> state
    end
  end

  defp accept_forward_payload(state, route, payload, body, binding_key) do
    binding =
      state.bindings
      |> Map.get(
        binding_key,
        new_binding(route, payload.stream_id, body.mesh_fragment_id, state.service)
      )
      |> refresh_binding(state.service)

    state = put_binding(state, binding)

    case Reassembly.insert(
           state.reassembly,
           route.route_id,
           body.mesh_fragment_id,
           body.mesh_fragment_offset,
           payload.payload_bytes,
           body.mesh_fragment_length,
           :interactive
         ) do
      {:ok, reassembly, {:incomplete, _group}} ->
        %{state | reassembly: reassembly}

      {:ok, reassembly, {:complete, request_bytes}} ->
        state
        |> Map.put(:reassembly, reassembly)
        |> dispatch_binding_request(binding_key, request_bytes)

      {:error, :reassembly_budget_exceeded} ->
        dispatch_error_response(state, binding_key, 413)
    end
  end

  defp dispatch_binding_request(state, binding_key, request_bytes) do
    %Binding{} = binding = Map.fetch!(state.bindings, binding_key)

    cond do
      circuit_open?(state) ->
        emit_quota_denied(:exit_dispatch, :exit_circuit_open)
        dispatch_error_response(state, binding_key, 503)

      active_binding_slots(state) > Map.get(state.service.opts, :max_active_bindings, 128) ->
        emit_quota_denied(:exit_dispatch, :exit_binding_limit)
        dispatch_error_response(state, binding_key, 503)

      map_size(state.task_refs) >= Map.get(state.service.opts, :max_active_tasks, 32) ->
        emit_quota_denied(:exit_dispatch, :exit_task_limit)
        dispatch_error_response(state, binding_key, 503)

      true ->
        case HttpRequest.parse(request_bytes, state.service.opts) do
          {:ok, %EgressRequest{} = request} ->
            case Policy.validate_request(request, state.service.opts) do
              :ok ->
                :telemetry.execute([:saffron_server, :exit, :request_attempt], %{count: 1}, %{
                  scheme: request.scheme
                })

                task =
                  Task.Supervisor.async_nolink(@task_supervisor, fn ->
                    perform_request(request, state.service.opts)
                  end)

                binding = %Binding{
                  binding
                  | phase: :requesting,
                    scheme: request.scheme,
                    url: request.url,
                    task: task
                }

                state
                |> put_binding(binding)
                |> put_in([:task_refs, task.ref], binding_key)

              {:error, :egress_policy_denied, reason} ->
                :telemetry.execute([:saffron_server, :exit, :policy_reject], %{count: 1}, %{
                  reason: reason,
                  scheme: request.scheme
                })

                emit_quota_denied(:exit_policy, :egress_policy_denied)
                dispatch_error_response(state, binding_key, 403)
            end

          {:error, :method_not_allowed} ->
            dispatch_error_response(state, binding_key, 405)

          {:error, :payload_too_large} ->
            dispatch_error_response(state, binding_key, 413)

          {:error, _reason} ->
            dispatch_error_response(state, binding_key, 400)
        end
    end
  end

  defp handle_task_result(state, ref, result) do
    case Map.pop(state.task_refs, ref) do
      {nil, _task_refs} ->
        state

      {binding_key, task_refs} ->
        Process.demonitor(ref, [:flush])

        case Map.get(state.bindings, binding_key) do
          nil ->
            %{state | task_refs: task_refs}

          %Binding{} = binding ->
            state = %{state | task_refs: task_refs}
            binding = %Binding{binding | task: nil}
            state = put_binding(state, binding)

            case result do
              {:ok, %EgressResponse{} = response} ->
                response_bytes = HttpResponse.serialize(response)

                :telemetry.execute([:saffron_server, :exit, :request_success], %{count: 1}, %{
                  scheme: binding.scheme || :unknown
                })

                :telemetry.execute(
                  [:saffron_server, :exit, :response_bytes],
                  %{value: byte_size(response_bytes)},
                  %{scheme: binding.scheme || :unknown}
                )

                state
                |> close_circuit(:success)
                |> dispatch_response(binding_key, response_bytes)

              {:error, status} when is_integer(status) ->
                :telemetry.execute([:saffron_server, :exit, :request_failure], %{count: 1}, %{
                  reason: status
                })

                state
                |> register_exit_failure(status)
                |> dispatch_error_response(binding_key, status)
            end
        end
    end
  end

  defp handle_task_down(state, ref, reason) do
    case Map.pop(state.task_refs, ref) do
      {nil, _task_refs} ->
        state

      {binding_key, task_refs} ->
        state = %{state | task_refs: task_refs}

        case Map.get(state.bindings, binding_key) do
          %Binding{} ->
            :telemetry.execute([:saffron_server, :exit, :request_failure], %{count: 1}, %{
              reason: inspect(reason)
            })

            state
            |> register_exit_failure(:task_down)
            |> dispatch_error_response(binding_key, 502)

          nil ->
            state
        end
    end
  end

  defp timeout_binding(state, binding_key) do
    case Map.get(state.bindings, binding_key) do
      nil ->
        state

      %Binding{phase: :receiving} ->
        dispatch_error_response(state, binding_key, 400)

      %Binding{phase: :requesting, task: %Task{} = task} ->
        _ = Task.shutdown(task, :brutal_kill)
        dispatch_error_response(state, binding_key, 504)

      %Binding{} ->
        cleanup_binding(state, binding_key, :ttl_expired)
    end
  end

  defp dispatch_error_response(state, binding_key, status) do
    dispatch_response(state, binding_key, HttpResponse.error(status) |> HttpResponse.serialize())
  end

  defp dispatch_response(state, binding_key, response_bytes) do
    case Map.get(state.bindings, binding_key) do
      nil ->
        state

      %Binding{} = binding ->
        route = binding.route
        max_bytes = SaffronServer.Config.current().mesh.opts.max_mesh_payload_bytes
        fragment_id = Map.get(state.reverse_fragment_ids, route.route_id, 1)

        {state, next_sequence} =
          response_bytes
          |> chunk_payload(max_bytes)
          |> Enum.with_index()
          |> Enum.reduce(
            {state, Map.get(state.reverse_sequences, route.route_id, 1)},
            fn {chunk_bytes, index}, {acc, sequence} ->
              internal =
                InternalPayload.encode(%InternalPayload.Data{
                  stream_id: binding.stream_id,
                  payload_bytes: chunk_bytes
                })

              next_hop_index = if(route.forwarder_id_ref, do: 1, else: 0)

              chunk = %MeshChunk{
                header: %MeshChunk.Header{
                  mesh_version: 1,
                  mesh_flags: 0x01,
                  route_id: route.route_id,
                  mesh_sequence: sequence,
                  hop_index: next_hop_index,
                  hop_count: route.hop_count,
                  mesh_body_length: 28 + byte_size(internal)
                },
                body: %MeshChunk.Body{
                  owner_gateway_id_ref: route.owner_id_ref,
                  exit_gateway_id_ref: route.exit_id_ref,
                  client_session_ref: route.session_ref,
                  mesh_fragment_id: fragment_id,
                  mesh_fragment_offset: index * max_bytes,
                  mesh_fragment_length: byte_size(response_bytes),
                  payload_bytes: internal
                }
              }

              key = Crypto.mesh_hop_key(route.route_secret, next_hop_index)
              nonce = Crypto.mesh_hop_nonce(route.route_secret, next_hop_index, sequence)
              {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)
              target = route.forwarder_id_ref || route.owner_id_ref
              :ok = Coordinator.send_mesh_chunk(target, packet, local_target?(target))

              timer_ref =
                Process.send_after(
                  self(),
                  {:retry_reverse, route.route_id, sequence},
                  Map.get(state.service.opts, :receive_timeout_ms, 5_000)
                )

              inflight = %Inflight{
                route: route,
                direction: :reverse,
                mesh_sequence: sequence,
                mesh_fragment_id: fragment_id,
                stream_id: binding.stream_id,
                payload_bytes: internal,
                payload_offset: index * max_bytes,
                payload_length: byte_size(response_bytes),
                timer_ref: timer_ref,
                retries: 0,
                binding_key: binding_key
              }

              acc =
                acc
                |> put_route_inflight(route.route_id, sequence, inflight)
                |> put_in([:reverse_sequences, route.route_id], sequence + 1)

              {acc, sequence + 1}
            end
          )

        state
        |> put_in([:reverse_fragment_ids, route.route_id], fragment_id + 1)
        |> put_in([:reverse_sequences, route.route_id], next_sequence)
        |> put_binding(%Binding{binding | phase: :responding, task: nil})
    end
  end

  defp retry_reverse(state, %Inflight{retries: retries} = inflight) when retries >= 2 do
    delete_inflight(state, inflight.route.route_id, inflight.mesh_sequence)
  end

  defp retry_reverse(state, %Inflight{} = inflight) do
    route = inflight.route
    retries = inflight.retries
    sequence = Map.get(state.reverse_sequences, route.route_id, inflight.mesh_sequence + 1)
    next_hop_index = if(route.forwarder_id_ref, do: 1, else: 0)

    chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: 1,
        mesh_flags: 0x01,
        route_id: route.route_id,
        mesh_sequence: sequence,
        hop_index: next_hop_index,
        hop_count: route.hop_count,
        mesh_body_length: 28 + byte_size(inflight.payload_bytes)
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: route.owner_id_ref,
        exit_gateway_id_ref: route.exit_id_ref,
        client_session_ref: route.session_ref,
        mesh_fragment_id: inflight.mesh_fragment_id,
        mesh_fragment_offset: inflight.payload_offset,
        mesh_fragment_length: inflight.payload_length,
        payload_bytes: inflight.payload_bytes
      }
    }

    key = Crypto.mesh_hop_key(route.route_secret, next_hop_index)
    nonce = Crypto.mesh_hop_nonce(route.route_secret, next_hop_index, sequence)
    {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)
    target = route.forwarder_id_ref || route.owner_id_ref
    :ok = Coordinator.send_mesh_chunk(target, packet, local_target?(target))

    timer_ref =
      Process.send_after(
        self(),
        {:retry_reverse, route.route_id, sequence},
        Map.get(state.service.opts, :receive_timeout_ms, 5_000)
      )

    state
    |> delete_inflight(route.route_id, inflight.mesh_sequence)
    |> put_route_inflight(route.route_id, sequence, %Inflight{
      inflight
      | mesh_sequence: sequence,
        retries: retries + 1,
        timer_ref: timer_ref
    })
    |> put_in([:reverse_sequences, route.route_id], sequence + 1)
  end

  defp acknowledge_reverse(state, %MeshChunk.Acknowledgement{} = acknowledgement) do
    route_id = acknowledgement.acked_route_id
    inflight_for_route = Map.get(state.inflight, route_id, %{})

    {:ok, acknowledged} =
      AckRangeSet.acknowledged_sequences(
        acknowledgement.acked_highest_contiguous,
        acknowledgement.ack_ranges
      )

    {acked, remaining} =
      inflight_for_route
      |> Enum.split_with(fn {mesh_sequence, _inflight} ->
        MapSet.member?(acknowledged, mesh_sequence)
      end)

    Enum.each(acked, fn {_mesh_sequence, %Inflight{timer_ref: timer_ref}} ->
      Process.cancel_timer(timer_ref)
    end)

    acked_binding_keys =
      acked
      |> Enum.map(fn {_mesh_sequence, %Inflight{binding_key: binding_key}} -> binding_key end)
      |> Enum.uniq()

    state = %{state | inflight: Map.put(state.inflight, route_id, Enum.into(remaining, %{}))}

    Enum.reduce(acked_binding_keys, state, fn binding_key, acc ->
      if inflight_for_binding?(acc, binding_key) do
        acc
      else
        cleanup_binding(acc, binding_key, :response_acked)
      end
    end)
  end

  defp inflight_for_binding?(state, binding_key) do
    Enum.any?(state.inflight, fn {_route_id, inflight_for_route} ->
      Enum.any?(inflight_for_route, fn {_sequence, inflight} ->
        inflight.binding_key == binding_key
      end)
    end)
  end

  defp perform_request(%EgressRequest{} = request, opts) do
    request_opts = [
      method: method_atom(request.method),
      url: request.url,
      headers: request.headers,
      body: request.body,
      raw: true,
      retry: Map.get(opts, :retry_enabled, false),
      redirect: false,
      http_errors: :return,
      connect_options: [timeout: Map.get(opts, :connect_timeout_ms, 1_000)],
      pool_timeout: Map.get(opts, :pool_timeout_ms, 1_000),
      receive_timeout: Map.get(opts, :receive_timeout_ms, 5_000),
      into: fn {:data, data}, {req, resp} ->
        existing = if is_binary(resp.body), do: resp.body, else: ""
        body = IO.iodata_to_binary([existing, data])

        if byte_size(body) > Map.get(opts, :max_response_bytes, 65_536) do
          {:halt, {req, %{resp | body: body}}}
        else
          {:cont, {req, %{resp | body: body}}}
        end
      end
    ]

    case Req.request(request_opts) do
      {:ok, response} ->
        body = if is_binary(response.body), do: response.body, else: ""

        if byte_size(body) > Map.get(opts, :max_response_bytes, 65_536) do
          {:error, 502}
        else
          maybe_follow_redirect(request, response, opts)
        end

      {:error, %Req.TransportError{reason: :timeout}} ->
        {:error, 504}

      {:error, %Req.TransportError{}} ->
        {:error, 502}

      {:error, %Req.HTTPError{}} ->
        {:error, 502}

      {:error, _reason} ->
        {:error, 502}
    end
  rescue
    _error -> {:error, 502}
  end

  defp maybe_follow_redirect(request, response, opts) do
    if Map.get(opts, :follow_redirects, false) and response.status in 300..399 do
      location = get_header(response.headers, "location")
      hops = Map.get(opts, :redirect_hops, 0)

      cond do
        hops >= Map.get(opts, :redirect_limit, 3) ->
          {:error, 502}

        not is_binary(location) ->
          {:error, 502}

        true ->
          next_opts = Map.put(opts, :redirect_hops, hops + 1)

          with {:ok, next_request} <- Policy.next_redirect_request(request, location, next_opts) do
            perform_request(next_request, next_opts)
          else
            _ -> {:error, 403}
          end
      end
    else
      body = if is_binary(response.body), do: response.body, else: ""
      {:ok, HttpResponse.success(response.status, response.headers, body)}
    end
  end

  defp method_atom("GET"), do: :get
  defp method_atom("HEAD"), do: :head
  defp method_atom("POST"), do: :post
  defp method_atom("PUT"), do: :put
  defp method_atom("PATCH"), do: :patch
  defp method_atom("DELETE"), do: :delete
  defp method_atom("OPTIONS"), do: :options

  defp send_ack(route, direction, highest_contiguous) do
    acknowledgement = %MeshChunk.Acknowledgement{
      acked_route_id: route.route_id,
      acked_highest_contiguous: highest_contiguous,
      ack_ranges: [],
      loss_hints: []
    }

    target = route.forwarder_id_ref || route.owner_id_ref
    :ok = Coordinator.send_mesh_ack(target, direction, acknowledgement, local_target?(target))
  end

  defp accept_window(state, route_id, direction, mesh_sequence) do
    window =
      get_in(state.windows, [{route_id, direction}]) ||
        ReplayWindow.new(
          Map.get(SaffronServer.Config.current().mesh.opts, :duplicate_window_size, 256)
        )

    ReplayWindow.accept(window, mesh_sequence)
  end

  defp put_window(state, route_id, direction, window) do
    %{state | windows: Map.put(state.windows, {route_id, direction}, window)}
  end

  defp put_route_inflight(state, route_id, mesh_sequence, inflight) do
    update_in(state.inflight, fn inflight_map ->
      Map.update(
        inflight_map,
        route_id,
        %{mesh_sequence => inflight},
        &Map.put(&1, mesh_sequence, inflight)
      )
    end)
  end

  defp delete_inflight(state, route_id, mesh_sequence) do
    update_in(state.inflight, fn inflight ->
      Map.update(inflight, route_id, %{}, &Map.delete(&1, mesh_sequence))
    end)
  end

  defp chunk_payload(payload, max_bytes) when byte_size(payload) <= max_bytes, do: [payload]

  defp chunk_payload(payload, max_bytes) do
    do_chunk_payload(payload, max_bytes, [])
  end

  defp do_chunk_payload(<<>>, _max_bytes, acc), do: Enum.reverse(acc)

  defp do_chunk_payload(payload, max_bytes, acc) when byte_size(payload) <= max_bytes do
    Enum.reverse([payload | acc])
  end

  defp do_chunk_payload(payload, max_bytes, acc) do
    <<chunk::binary-size(max_bytes), rest::binary>> = payload
    do_chunk_payload(rest, max_bytes, [chunk | acc])
  end

  defp new_binding(route, stream_id, mesh_fragment_id, service) do
    timer_ref =
      Process.send_after(
        self(),
        {:binding_timeout, {route.route_id, mesh_fragment_id}},
        Map.get(service.opts, :binding_ttl_ms, 15_000)
      )

    %Binding{
      key: {route.route_id, mesh_fragment_id},
      route: route,
      stream_id: stream_id,
      mesh_fragment_id: mesh_fragment_id,
      phase: :receiving,
      created_at_ms: System.monotonic_time(:millisecond),
      timer_ref: timer_ref
    }
  end

  defp refresh_binding(%Binding{} = binding, service) do
    Process.cancel_timer(binding.timer_ref)

    timer_ref =
      Process.send_after(
        self(),
        {:binding_timeout, binding.key},
        Map.get(service.opts, :binding_ttl_ms, 15_000)
      )

    %Binding{binding | timer_ref: timer_ref}
  end

  defp put_binding(state, %Binding{} = binding) do
    %{state | bindings: Map.put(state.bindings, binding.key, binding)}
  end

  defp cleanup_binding(state, binding_key, reason) do
    case Map.pop(state.bindings, binding_key) do
      {nil, _bindings} ->
        state

      {%Binding{timer_ref: timer_ref}, bindings} ->
        Process.cancel_timer(timer_ref)

        :telemetry.execute([:saffron_server, :exit, :binding_cleanup], %{count: 1}, %{
          reason: reason
        })

        %{state | bindings: bindings}
    end
  end

  defp active_binding_slots(state) do
    Enum.count(state.bindings, fn {_key, binding} ->
      binding.phase in [:receiving, :requesting]
    end)
  end

  defp circuit_open?(state) do
    case state.circuit do
      %{state: :open, open_until_ms: open_until_ms} when is_integer(open_until_ms) ->
        open_until_ms > System.monotonic_time(:millisecond)

      _ ->
        false
    end
  end

  defp register_exit_failure(state, reason) do
    threshold = Map.get(state.service.opts, :exit_failure_threshold, 3)
    cooldown_ms = Map.get(state.service.opts, :exit_circuit_cooldown_ms, 10_000)
    failures = state.circuit.consecutive_failures + 1

    if failures >= threshold do
      open_until_ms = System.monotonic_time(:millisecond) + cooldown_ms

      :telemetry.execute([:saffron_server, :exit, :circuit_state_change], %{count: 1}, %{
        state: :open,
        reason: reason
      })

      %{
        state
        | circuit: %{state: :open, consecutive_failures: failures, open_until_ms: open_until_ms}
      }
    else
      %{state | circuit: %{state.circuit | consecutive_failures: failures}}
    end
  end

  defp close_circuit(state, _reason) do
    if state.circuit.state == :open or state.circuit.consecutive_failures > 0 do
      :telemetry.execute([:saffron_server, :exit, :circuit_state_change], %{count: 1}, %{
        state: :closed,
        reason: :success
      })
    end

    %{state | circuit: %{state: :closed, consecutive_failures: 0, open_until_ms: nil}}
  end

  defp emit_quota_denied(surface, reason) do
    :telemetry.execute([:saffron_server, :quota, :denied], %{count: 1}, %{
      surface: surface,
      reason: reason
    })
  end

  defp get_header(headers, name) do
    headers
    |> List.wrap()
    |> Enum.find_value(fn
      {key, value} when is_binary(key) ->
        if String.downcase(key) == name do
          List.wrap(value) |> List.first()
        end

      _ ->
        nil
    end)
  end

  defp local_target?(target), do: target == Coordinator.local_node_id_ref()
end

defmodule SaffronServer.Mesh.RouteManager do
  @moduledoc """
  Owner-authoritative mesh route manager.

  This process chooses routes for owner-submitted payloads, installs route-local
  forwarding material on forwarder and exit peers, tracks inflight mesh
  sequences, and handles fallback or repair without transferring client session
  authority away from the owner gateway.
  """

  use GenServer

  alias SaffronServer.Config
  alias SaffronServer.Config.Service
  alias SaffronServer.Core.{AckRangeSet, Crypto, MeshChunk, ReplayWindow}
  alias SaffronServer.Gateway

  alias SaffronServer.Mesh.{
    Coordinator,
    Inflight,
    InternalPayload,
    RouteContext,
    RouteInstall
  }

  alias SaffronServer.SystemTables

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec submit_owner_payload(non_neg_integer(), non_neg_integer(), binary(), map()) ::
          :ok | {:error, atom()}
  def submit_owner_payload(session_ref, stream_id, payload, metadata) do
    GenServer.call(__MODULE__, {:submit_owner_payload, session_ref, stream_id, payload, metadata})
  end

  @spec route_status(non_neg_integer()) :: map() | nil
  def route_status(session_ref) do
    GenServer.call(__MODULE__, {:route_status, session_ref})
  end

  @spec handle_mesh_ack(:forward | :reverse, MeshChunk.Acknowledgement.t()) :: :ok
  def handle_mesh_ack(direction, acknowledgement) do
    GenServer.cast(__MODULE__, {:mesh_ack, direction, acknowledgement})
  end

  @spec handle_reverse_chunk(binary()) :: :ok
  def handle_reverse_chunk(packet) do
    GenServer.cast(__MODULE__, {:reverse_chunk, packet})
  end

  @spec handle_congestion(MeshChunk.CongestionSignal.t()) :: :ok
  def handle_congestion(signal) do
    GenServer.cast(__MODULE__, {:congestion, signal})
  end

  @impl true
  def init(%Service{} = service) do
    {:ok,
     %{
       service: service,
       next_route_id: 0xA1,
       routes_by_session: %{},
       reverse_windows: %{},
       next_fragment_id: %{},
       forward_sequences: %{},
       inflight: %{},
       peer_penalties: %{}
     }}
  end

  @impl true
  def handle_call({:route_status, session_ref}, _from, state) do
    route = Map.get(state.routes_by_session, session_ref)

    reply =
      if route do
        %{
          route_id: route.route_id,
          session_ref: route.session_ref,
          selected_gateway_id:
            case SaffronServer.Gateway.Selection.selected_gateway(path_family: "dns-ingress") do
              {:ok, candidate} -> candidate.gateway_id
              _ -> nil
            end,
          owner_id_ref: route.owner_id_ref,
          forwarder_id_ref: route.forwarder_id_ref,
          exit_id_ref: route.exit_id_ref,
          hop_count: route.hop_count,
          score: route.score,
          shape: route.shape,
          fallback?: route.fallback?,
          inflight: map_size(Map.get(state.inflight, route.route_id, %{}))
        }
      end

    {:reply, reply, state}
  end

  def handle_call(
        {:submit_owner_payload, session_ref, stream_id, payload, metadata},
        _from,
        state
      ) do
    case ensure_route(state, session_ref, metadata) do
      {:ok, route, state} ->
        state = dispatch_payload(state, route, stream_id, payload)
        {:reply, :ok, state}

      {:error, reason, state} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_cast({:mesh_ack, :forward, %MeshChunk.Acknowledgement{} = acknowledgement}, state) do
    {:noreply, acknowledge_forward(state, acknowledgement)}
  end

  def handle_cast({:mesh_ack, :reverse, acknowledgement}, state) do
    :ok = SaffronServer.Exit.Coordinator.handle_ack(:reverse, acknowledgement)
    {:noreply, state}
  end

  def handle_cast({:reverse_chunk, packet}, state) do
    {:noreply, receive_reverse_chunk(state, packet)}
  end

  def handle_cast({:congestion, %MeshChunk.CongestionSignal{} = signal}, state) do
    {:noreply, react_to_congestion(state, signal)}
  end

  @impl true
  def handle_info({:retry_forward, route_id, mesh_sequence}, state) do
    case get_in(state.inflight, [route_id, mesh_sequence]) do
      %Inflight{} = inflight ->
        {:noreply, retry_forward(state, inflight)}

      _ ->
        {:noreply, state}
    end
  end

  defp ensure_route(state, session_ref, metadata) do
    case Map.get(state.routes_by_session, session_ref) do
      %RouteContext{} = route ->
        if route_still_usable?(route) do
          {:ok, route, state}
        else
          new_state = drop_route(state, route)
          ensure_route(new_state, session_ref, metadata)
        end

      nil ->
        build_route(state, session_ref, metadata)
    end
  end

  defp build_route(state, session_ref, metadata) do
    runtime = Config.current()

    with :ok <- ensure_bootstrap_active(runtime),
         {:ok, _selected_gateway} <-
           SaffronServer.Gateway.Selection.selected_gateway(path_family: "dns-ingress") do
      do_build_route(state, session_ref, metadata)
    else
      _ -> {:error, :no_route_available, state}
    end
  end

  defp do_build_route(state, session_ref, metadata) do
    peer_status = Coordinator.peer_status()
    owner_id_ref = Coordinator.local_node_id_ref()

    route_id = state.next_route_id

    route_secret =
      metadata
      |> Map.fetch!(:mesh_traffic_secret)
      |> Crypto.mesh_route_secret(route_id)

    current_route = Map.get(state.routes_by_session, session_ref)

    route =
      choose_scored_route(
        state,
        peer_status,
        owner_id_ref,
        session_ref,
        route_id,
        route_secret,
        current_route
      )

    if route do
      install_route(route)
      :ets.insert(SystemTables.route_index(), {route.route_id, session_ref})

      state =
        state
        |> put_in([:routes_by_session, session_ref], route)
        |> Map.put(:next_route_id, route_id + 1)

      :telemetry.execute([:saffron_server, :mesh, :route_selection], %{count: 1}, %{
        shape: route.shape,
        reason: if(route.fallback?, do: :fallback, else: :preferred)
      })

      if route.fallback? do
        :telemetry.execute([:saffron_server, :mesh, :fallback_activation], %{count: 1}, %{
          route_id: route.route_id,
          cause: fallback_cause(route)
        })
      end

      {:ok, route, state}
    else
      :telemetry.execute([:saffron_server, :quota, :denied], %{count: 1}, %{
        surface: :route_creation,
        reason: :route_unavailable
      })

      {:error, :no_route_available, state}
    end
  end

  defp install_route(%RouteContext{} = route) do
    install = %RouteInstall{
      route_id: route.route_id,
      owner_id_ref: route.owner_id_ref,
      forwarder_id_ref: route.forwarder_id_ref,
      exit_id_ref: route.exit_id_ref,
      hop_count: route.hop_count,
      route_secret: route.route_secret
    }

    if route.forwarder_id_ref do
      :ok =
        Coordinator.send_route_install(
          route.forwarder_id_ref,
          install,
          route.forwarder_id_ref == Coordinator.local_node_id_ref()
        )
    end

    :ok =
      Coordinator.send_route_install(
        route.exit_id_ref,
        install,
        route.exit_id_ref == Coordinator.local_node_id_ref()
      )
  end

  defp dispatch_payload(state, %RouteContext{} = route, stream_id, payload) do
    max_bytes = Map.get(state.service.opts, :max_mesh_payload_bytes, 512)
    fragment_id = Map.get(state.next_fragment_id, route.route_id, 1)

    payload
    |> chunk_payload(max_bytes)
    |> Enum.with_index()
    |> Enum.reduce(state, fn {chunk_bytes, index}, acc ->
      sequence = Map.get(acc.forward_sequences, route.route_id, 1)

      internal =
        InternalPayload.encode(%InternalPayload.Data{
          stream_id: stream_id,
          payload_bytes: chunk_bytes
        })

      first_hop_index = if(route.forwarder_id_ref, do: 1, else: 1)

      mesh_chunk = %MeshChunk{
        header: %MeshChunk.Header{
          mesh_version: 1,
          mesh_flags: 0x00,
          route_id: route.route_id,
          mesh_sequence: sequence,
          hop_index: first_hop_index,
          hop_count: route.hop_count,
          mesh_body_length: 28 + byte_size(internal)
        },
        body: %MeshChunk.Body{
          owner_gateway_id_ref: route.owner_id_ref,
          exit_gateway_id_ref: route.exit_id_ref,
          client_session_ref: route.session_ref,
          mesh_fragment_id: fragment_id,
          mesh_fragment_offset: index * max_bytes,
          mesh_fragment_length: byte_size(payload),
          payload_bytes: internal
        }
      }

      key = Crypto.mesh_hop_key(route.route_secret, first_hop_index)
      nonce = Crypto.mesh_hop_nonce(route.route_secret, first_hop_index, sequence)
      {:ok, packet} = MeshChunk.encrypt(mesh_chunk, key, nonce)
      target = route.forwarder_id_ref || route.exit_id_ref
      :ok = Coordinator.send_mesh_chunk(target, packet, target == Coordinator.local_node_id_ref())

      timer_ref =
        Process.send_after(
          self(),
          {:retry_forward, route.route_id, sequence},
          Map.get(state.service.opts, :ack_timeout_ms, 500)
        )

      inflight = %Inflight{
        route: route,
        direction: :forward,
        mesh_sequence: sequence,
        mesh_fragment_id: fragment_id,
        stream_id: stream_id,
        payload_bytes: chunk_bytes,
        payload_offset: index * max_bytes,
        payload_length: byte_size(payload),
        timer_ref: timer_ref,
        retries: 0
      }

      :telemetry.execute([:saffron_server, :transport, :fragment_sent], %{count: 1}, %{
        direction: :mesh_forward
      })

      acc
      |> put_route_inflight(route.route_id, sequence, inflight)
      |> put_in([:forward_sequences, route.route_id], sequence + 1)
    end)
    |> put_in([:next_fragment_id, route.route_id], fragment_id + 1)
  end

  defp acknowledge_forward(state, %MeshChunk.Acknowledgement{} = acknowledgement) do
    route_id = acknowledgement.acked_route_id
    inflight_for_route = Map.get(state.inflight, route_id, %{})

    {:ok, acknowledged} =
      AckRangeSet.acknowledged_sequences(
        acknowledgement.acked_highest_contiguous,
        acknowledgement.ack_ranges
      )

    {acked, remaining} =
      inflight_for_route
      |> Enum.split_with(fn {mesh_sequence, _} -> MapSet.member?(acknowledged, mesh_sequence) end)

    Enum.each(acked, fn {_mesh_sequence, %Inflight{timer_ref: timer_ref}} ->
      Process.cancel_timer(timer_ref)
    end)

    :telemetry.execute([:saffron_server, :transport, :fragment_acked], %{count: 1}, %{
      direction: :mesh_forward
    })

    state
    |> Map.put(:inflight, Map.put(state.inflight, route_id, Enum.into(remaining, %{})))
    |> maybe_reduce_route_penalty(route_by_id(state, route_id))
  end

  defp receive_reverse_chunk(state, packet) do
    with {:ok, header, _rest} <- MeshChunk.decode_header(packet),
         %RouteContext{} = route <- route_by_id(state, header.route_id),
         true <- header.hop_index == 0,
         {:ok, window} <- accept_reverse_window(state, route.route_id, header.mesh_sequence),
         key <- Crypto.mesh_hop_key(route.route_secret, 0),
         nonce <- Crypto.mesh_hop_nonce(route.route_secret, 0, header.mesh_sequence),
         {:ok, chunk} <- MeshChunk.decrypt(packet, key, nonce),
         {:ok, %InternalPayload.Data{} = payload} <-
           InternalPayload.decode(chunk.body.payload_bytes) do
      state = put_reverse_window(state, route.route_id, window)

      :ok =
        Gateway.enqueue_downlink(route.session_ref, %{
          priority: :interactive,
          stream_id: payload.stream_id,
          payload: payload.payload_bytes
        })

      case SaffronServer.Gateway.Selection.selected_gateway(path_family: "dns-ingress") do
        {:ok, candidate} ->
          SaffronServer.Gateway.Selection.report_useful_delivery(candidate.gateway_id)

        _ ->
          :ok
      end

      acknowledgement = %MeshChunk.Acknowledgement{
        acked_route_id: route.route_id,
        acked_highest_contiguous: header.mesh_sequence,
        ack_ranges: [],
        loss_hints: []
      }

      target = route.forwarder_id_ref || route.exit_id_ref

      :ok =
        Coordinator.send_mesh_ack(
          target,
          :reverse,
          acknowledgement,
          target == Coordinator.local_node_id_ref()
        )

      state
    else
      _ -> state
    end
  end

  defp retry_forward(state, %Inflight{retries: retries} = inflight) do
    retry_budget = Map.get(state.service.opts, :retry_budget, 2)

    if retries >= retry_budget do
      report_selected_gateway_failure()

      state
      |> increment_route_penalty(inflight.route, 2)
      |> repair_route(inflight.route.session_ref, inflight)
    else
      do_retry_forward(state, inflight)
    end
  end

  defp do_retry_forward(state, %Inflight{} = inflight) do
    route = inflight.route
    retries = inflight.retries
    sequence = Map.get(state.forward_sequences, route.route_id, inflight.mesh_sequence + 1)
    first_hop_index = if(route.forwarder_id_ref, do: 1, else: 1)

    internal =
      InternalPayload.encode(%InternalPayload.Data{
        stream_id: inflight.stream_id,
        payload_bytes: inflight.payload_bytes
      })

    mesh_chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: 1,
        mesh_flags: 0x00,
        route_id: route.route_id,
        mesh_sequence: sequence,
        hop_index: first_hop_index,
        hop_count: route.hop_count,
        mesh_body_length: 28 + byte_size(internal)
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: route.owner_id_ref,
        exit_gateway_id_ref: route.exit_id_ref,
        client_session_ref: route.session_ref,
        mesh_fragment_id: inflight.mesh_fragment_id,
        mesh_fragment_offset: inflight.payload_offset,
        mesh_fragment_length: inflight.payload_length,
        payload_bytes: internal
      }
    }

    key = Crypto.mesh_hop_key(route.route_secret, first_hop_index)
    nonce = Crypto.mesh_hop_nonce(route.route_secret, first_hop_index, sequence)
    {:ok, packet} = MeshChunk.encrypt(mesh_chunk, key, nonce)
    target = route.forwarder_id_ref || route.exit_id_ref
    :ok = Coordinator.send_mesh_chunk(target, packet, target == Coordinator.local_node_id_ref())

    timer_ref =
      Process.send_after(
        self(),
        {:retry_forward, route.route_id, sequence},
        Map.get(state.service.opts, :ack_timeout_ms, 500)
      )

    :telemetry.execute([:saffron_server, :transport, :fragment_retransmit], %{count: 1}, %{
      direction: :mesh_forward
    })

    state
    |> increment_route_penalty(route, 1)
    |> update_in([:inflight, route.route_id], &Map.delete(&1 || %{}, inflight.mesh_sequence))
    |> put_route_inflight(route.route_id, sequence, %Inflight{
      inflight
      | mesh_sequence: sequence,
        retries: retries + 1,
        timer_ref: timer_ref
    })
    |> put_in([:forward_sequences, route.route_id], sequence + 1)
  end

  defp repair_route(state, session_ref, %Inflight{} = inflight) do
    state = drop_route(state, inflight.route)

    case ensure_route(state, session_ref, %{
           mesh_traffic_secret: inflight.route.route_secret,
           mesh_nonce_base: <<0::96>>
         }) do
      {:ok, route, state} ->
        dispatch_payload(state, route, inflight.stream_id, inflight.payload_bytes)

      {:error, _reason, state} ->
        state
    end
  end

  defp react_to_congestion(state, %MeshChunk.CongestionSignal{route_id: route_id} = signal) do
    if signal.queue_pressure_class == 3 or signal.drop_pressure_class == 3 or
         signal.latency_pressure_class == 3 do
      report_selected_gateway_failure()

      case route_by_id(state, route_id) do
        nil ->
          state

        route ->
          state
          |> increment_route_penalty(route, 2)
          |> drop_route(route)
      end
    else
      state
    end
  end

  defp drop_route(state, %RouteContext{} = route) do
    :ets.delete(SystemTables.route_index(), route.route_id)

    :telemetry.execute([:saffron_server, :mesh, :route_change], %{count: 1}, %{
      route_id: route.route_id
    })

    %{
      state
      | routes_by_session: Map.delete(state.routes_by_session, route.session_ref),
        inflight: Map.delete(state.inflight, route.route_id)
    }
  end

  defp route_still_usable?(%RouteContext{forwarder_id_ref: nil, exit_id_ref: exit_id_ref}) do
    exit_id_ref == Coordinator.local_node_id_ref() or Coordinator.connected_peer?(exit_id_ref)
  end

  defp route_still_usable?(%RouteContext{
         forwarder_id_ref: forwarder_id_ref,
         exit_id_ref: exit_id_ref
       }) do
    Coordinator.connected_peer?(forwarder_id_ref) and Coordinator.connected_peer?(exit_id_ref)
  end

  defp route_by_id(state, route_id) do
    Enum.find_value(state.routes_by_session, fn {_session_ref, route} ->
      if route.route_id == route_id, do: route
    end)
  end

  defp accept_reverse_window(state, route_id, mesh_sequence) do
    window =
      Map.get(state.reverse_windows, route_id) ||
        ReplayWindow.new(Map.get(state.service.opts, :duplicate_window_size, 256))

    ReplayWindow.accept(window, mesh_sequence)
  end

  defp put_reverse_window(state, route_id, window) do
    %{state | reverse_windows: Map.put(state.reverse_windows, route_id, window)}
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

  defp ensure_bootstrap_active(%{bootstrap_state: :active}), do: :ok
  defp ensure_bootstrap_active(%{bootstrap_state: :revoked}), do: {:error, :bootstrap_revoked}
  defp ensure_bootstrap_active(_runtime), do: {:error, :bootstrap_inactive}

  defp fallback_cause(%RouteContext{
         forwarder_id_ref: nil,
         owner_id_ref: owner_id_ref,
         exit_id_ref: owner_id_ref
       }),
       do: :local_owner_exit

  defp fallback_cause(%RouteContext{forwarder_id_ref: nil}), do: :direct_exit

  defp choose_scored_route(
         state,
         peer_status,
         owner_id_ref,
         session_ref,
         route_id,
         route_secret,
         current_route
       ) do
    now_ms = System.monotonic_time(:millisecond)

    candidate =
      peer_status
      |> build_route_candidates(
        owner_id_ref,
        current_route,
        state.service.opts,
        state.peer_penalties
      )
      |> List.first()

    if candidate && candidate.score >= minimum_route_score(candidate.shape) do
      %RouteContext{
        route_id: route_id,
        session_ref: session_ref,
        owner_id_ref: owner_id_ref,
        forwarder_id_ref: candidate.forwarder_id_ref,
        exit_id_ref: candidate.exit_id_ref,
        hop_count: candidate.hop_count,
        route_secret: route_secret,
        created_at_ms: now_ms,
        score: candidate.score,
        shape: candidate.shape,
        fallback?: candidate.shape != :owner_forwarder_exit
      }
    end
  end

  defp build_route_candidates(
         peer_status,
         owner_id_ref,
         current_route,
         service_opts,
         peer_penalties
       ) do
    exits =
      peer_status
      |> Enum.filter(fn {_id, peer} -> peer.connected? and peer.role == :exit end)
      |> sort_peers()

    forwarders =
      peer_status
      |> Enum.filter(fn {_id, peer} -> peer.connected? and peer.role == :forwarder end)
      |> sort_peers()

    separated =
      for {forwarder_id_ref, _forwarder} <- forwarders,
          {exit_id_ref, _exit} <- exits,
          forwarder_id_ref != exit_id_ref do
        %{
          forwarder_id_ref: forwarder_id_ref,
          exit_id_ref: exit_id_ref,
          hop_count: 3,
          shape: :owner_forwarder_exit,
          score:
            100 +
              continuity_bonus(current_route, forwarder_id_ref, exit_id_ref) -
              route_penalty(peer_penalties, [forwarder_id_ref, exit_id_ref])
        }
      end

    direct =
      for {exit_id_ref, _exit} <- exits do
        %{
          forwarder_id_ref: nil,
          exit_id_ref: exit_id_ref,
          hop_count: 2,
          shape: :owner_exit,
          score:
            40 + continuity_bonus(current_route, nil, exit_id_ref) -
              route_penalty(peer_penalties, [exit_id_ref])
        }
      end

    local_fallback =
      if Map.get(service_opts, :allow_owner_exit_fallback, true) do
        [
          %{
            forwarder_id_ref: nil,
            exit_id_ref: owner_id_ref,
            hop_count: 2,
            shape: :owner_local_exit,
            score: 5 - route_penalty(peer_penalties, [owner_id_ref])
          }
        ]
      else
        []
      end

    (separated ++ direct ++ local_fallback)
    |> Enum.filter(&(&1.score > 0))
    |> Enum.sort_by(fn candidate ->
      {-candidate.score, shape_rank(candidate.shape), candidate.exit_id_ref,
       candidate.forwarder_id_ref || 0}
    end)
  end

  defp continuity_bonus(%RouteContext{} = route, forwarder_id_ref, exit_id_ref) do
    cond do
      route.forwarder_id_ref == forwarder_id_ref and route.exit_id_ref == exit_id_ref -> 15
      route.exit_id_ref == exit_id_ref -> 10
      true -> 0
    end
  end

  defp continuity_bonus(_route, _forwarder_id_ref, _exit_id_ref), do: 0

  defp route_penalty(peer_penalties, peer_ids) do
    Enum.reduce(peer_ids, 0, fn peer_id, acc -> acc + Map.get(peer_penalties, peer_id, 0) end)
  end

  defp increment_route_penalty(state, nil, _amount), do: state

  defp increment_route_penalty(state, %RouteContext{} = route, amount) do
    peer_ids = Enum.reject([route.forwarder_id_ref, route.exit_id_ref], &is_nil/1)

    penalties =
      Enum.reduce(peer_ids, state.peer_penalties, fn peer_id, acc ->
        Map.update(acc, peer_id, amount, &min(&1 + amount, 20))
      end)

    %{state | peer_penalties: penalties}
  end

  defp maybe_reduce_route_penalty(state, nil), do: state

  defp maybe_reduce_route_penalty(state, %RouteContext{} = route) do
    peer_ids = Enum.reject([route.forwarder_id_ref, route.exit_id_ref], &is_nil/1)

    penalties =
      Enum.reduce(peer_ids, state.peer_penalties, fn peer_id, acc ->
        case Map.get(acc, peer_id, 0) do
          0 -> acc
          value -> Map.put(acc, peer_id, max(value - 1, 0))
        end
      end)

    %{state | peer_penalties: penalties}
  end

  defp shape_rank(:owner_forwarder_exit), do: 0
  defp shape_rank(:owner_exit), do: 1
  defp shape_rank(:owner_local_exit), do: 2
  defp shape_rank(_shape), do: 3

  defp minimum_route_score(:owner_forwarder_exit), do: 60
  defp minimum_route_score(:owner_exit), do: 20
  defp minimum_route_score(:owner_local_exit), do: 1
  defp minimum_route_score(_shape), do: 1000

  defp sort_peers(peers) do
    Enum.sort_by(peers, fn {node_id_ref, peer} ->
      {
        Map.get(peer, :connected_at_ms) || 0,
        role_rank(peer.role),
        node_id_ref
      }
    end)
  end

  defp role_rank(:forwarder), do: 0
  defp role_rank(:exit), do: 1
  defp role_rank(_role), do: 2

  defp report_selected_gateway_failure do
    case SaffronServer.Gateway.Selection.selected_gateway(path_family: "dns-ingress") do
      {:ok, candidate} -> SaffronServer.Gateway.Selection.report_failure(candidate.gateway_id)
      _ -> :ok
    end
  end
end

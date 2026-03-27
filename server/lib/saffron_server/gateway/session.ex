defmodule SaffronServer.Gateway.Session do
  @moduledoc """
  Authoritative owner-side session process for one active client session.
  """

  use GenServer

  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Core.Envelope
  alias SaffronServer.Core.Envelope.Payload

  alias SaffronServer.Core.{
    AckRange,
    AckRangeSet,
    Crypto,
    FragmentBudget,
    PathState,
    Reassembly,
    ReplayWindow,
    Stream
  }

  alias SaffronServer.Core.StateMachine.Gateway, as: GatewayStateMachine
  alias SaffronServer.Gateway.{DownlinkItem, RequestContext, ResponseScheduler, SessionState}
  alias SaffronServer.SystemTables

  @control_close_request 1
  @control_stream_reset 2
  @type response :: :empty | {:payload, binary()} | {:error, atom()}

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :session_result).session_ref},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @spec handle_client_packet(pid(), binary() | RequestContext.t()) :: response()
  def handle_client_packet(pid, %RequestContext{} = request) when is_pid(pid) do
    GenServer.call(pid, {:client_packet, request})
  end

  def handle_client_packet(pid, packet) when is_pid(pid) and is_binary(packet) do
    handle_client_packet(pid, %RequestContext{
      dns_id: 0,
      rd: false,
      domain: ~c"",
      query: nil,
      payload: packet
    })
  end

  @spec enqueue_downlink(pid(), DownlinkItem.t() | map()) :: :ok | {:error, atom()}
  def enqueue_downlink(pid, item) when is_pid(pid) do
    GenServer.call(pid, {:enqueue_downlink, item})
  end

  @spec mark_non_renewable(pid(), atom()) :: :ok
  def mark_non_renewable(pid, reason) when is_pid(pid) and is_atom(reason) do
    GenServer.cast(pid, {:mark_non_renewable, reason})
  end

  @spec status(pid()) :: map()
  def status(pid) when is_pid(pid) do
    GenServer.call(pid, :status)
  end

  @impl true
  def init(opts) do
    %Establishment.ServerResult{} = session_result = Keyword.fetch!(opts, :session_result)
    %Profile{} = profile = Keyword.fetch!(opts, :profile)
    upload_sink = Keyword.fetch!(opts, :upload_sink)
    now_ms = System.monotonic_time(:millisecond)

    state =
      %SessionState{
        session_ref: session_result.session_ref,
        epoch_ref: session_result.initial_epoch_ref,
        bootstrap_record_id: session_result.bootstrap_record_id,
        authorization_revocation_handle: session_result.authorization_object.revocation_handle,
        gateway_state: :active,
        mode: profile.default_mode,
        profile: profile,
        established_at_ms: now_ms,
        last_client_activity_ms: now_ms,
        credential_expires_at_unix: session_result.authorization_object.not_after,
        send_sequence: 1,
        replay_window: ReplayWindow.new(max(profile.streams.max_inflight_fragments * 32, 128)),
        reassembly:
          Reassembly.new(
            max_groups: profile.streams.active_streams * 4,
            max_bytes:
              profile.queues.interactive_queue_bytes + profile.queues.background_queue_bytes
          ),
        traffic_secret_c2g: session_result.traffic_secret_c2g,
        traffic_secret_g2c: session_result.traffic_secret_g2c,
        mesh_traffic_secret: session_result.mesh_traffic_secret,
        mesh_nonce_base: session_result.mesh_nonce_base,
        nonce_base_c2g: session_result.nonce_base_c2g,
        nonce_base_g2c: session_result.nonce_base_g2c,
        renewable?: session_result.recovery_allowed,
        upload_sink: upload_sink
      }
      |> schedule_credential_expiry()

    :ets.insert(SystemTables.session_index(), {session_result.session_ref, self()})
    {:ok, state}
  end

  @impl true
  def terminate(_reason, %SessionState{} = state) do
    cancel_timer(state.credential_expiry_timer_ref)
    cancel_timer(state.close_grace_timer_ref)
    :ets.delete(SystemTables.session_index(), state.session_ref)

    :telemetry.execute(
      [:saffron_server, :session, :lifetime],
      %{value: System.monotonic_time(:millisecond) - state.established_at_ms},
      %{profile: state.profile.id}
    )

    :ok
  end

  @impl true
  def handle_call(:status, _from, %SessionState{} = state) do
    {:reply,
     %{
       session_ref: state.session_ref,
       epoch_ref: state.epoch_ref,
       gateway_state: state.gateway_state,
       renewable?: state.renewable?,
       renewal_block_reason: state.renewal_block_reason,
       mode: state.mode,
       send_sequence: state.send_sequence,
       queue_bytes: state.queue_bytes,
       close_reason: state.close_reason,
       last_client_activity_ms: state.last_client_activity_ms,
       last_keepalive_at_ms: state.last_keepalive_at_ms,
       current_path_id: state.current_path_id,
       current_fragment_budget: state.current_fragment_budget,
       path_states: state.path_states,
       streams: state.stream_table,
       outbound_inflight: map_size(state.outbound_inflight)
     }, state}
  end

  def handle_call({:enqueue_downlink, item}, _from, %SessionState{} = state) do
    with {:ok, item} <- normalize_downlink_item(item),
         {:ok, state} <- enqueue_item(state, item) do
      {:reply, :ok, state}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:client_packet, %RequestContext{} = request}, _from, %SessionState{} = state) do
    reply =
      case handle_authenticated_packet(state, request) do
        {:ok, response, next_state} ->
          {:reply, response, next_state}

        {:error, reason, next_state} ->
          {response, next_state} = build_error_response(next_state, reason)
          {:reply, response, next_state}
      end

    reply
  end

  @impl true
  def handle_cast({:mark_non_renewable, reason}, %SessionState{} = state) do
    {:noreply, maybe_mark_non_renewable(state, reason)}
  end

  def handle_cast({:mark_non_renewable_if, {:bootstrap_record_id, record_id}, reason}, state) do
    next_state =
      if state.bootstrap_record_id == record_id do
        maybe_mark_non_renewable(state, reason)
      else
        state
      end

    {:noreply, next_state}
  end

  def handle_cast(
        {:mark_non_renewable_if, {:authorization_revocation_handle, handle}, reason},
        state
      ) do
    next_state =
      if state.authorization_revocation_handle == handle do
        maybe_mark_non_renewable(state, reason)
      else
        state
      end

    {:noreply, next_state}
  end

  @impl true
  def handle_info(:credential_expiry, %SessionState{} = state) do
    {:noreply, state |> maybe_enter_closing(:credential_expiry) |> ensure_close_grace_timer()}
  end

  def handle_info(:close_timeout, %SessionState{} = state) do
    {:stop, :normal, maybe_force_expired(state)}
  end

  defp handle_authenticated_packet(
         %SessionState{} = state,
         %RequestContext{payload: packet} = request
       )
       when is_binary(packet) do
    state = attach_request_path(state, request)

    with {:ok, visible_header, _rest} <- Envelope.decode_visible(packet),
         true <- visible_header.session_ref == state.session_ref || {:error, :wrong_session},
         true <- visible_header.epoch_ref == state.epoch_ref || {:error, :epoch_mismatch},
         nonce <-
           Crypto.nonce_from_epoch_sequence(
             state.nonce_base_c2g,
             visible_header.epoch_ref,
             visible_header.sequence_ref
           ),
         {:ok, envelope} <- Envelope.decrypt(packet, state.traffic_secret_c2g, nonce),
         {:ok, replay_window} <-
           ReplayWindow.accept(state.replay_window, visible_header.sequence_ref) do
      state = %SessionState{state | replay_window: replay_window}
      state = mark_valid_authenticated_message(state)
      state = process_envelope(state, envelope, visible_header.sequence_ref)
      state = maybe_restore_active(state)
      {response, next_state} = build_next_response(state)
      {:ok, response, next_state}
    else
      {:error, verdict} when verdict in [:duplicate, :too_old] ->
        :telemetry.execute(
          [:saffron_server, :transport, :replay_reject],
          %{count: 1},
          %{direction: :client_to_gateway}
        )

        {:error, verdict, state}

      {:error, :auth_failed} ->
        :telemetry.execute(
          [:saffron_server, :transport, :auth_failure],
          %{count: 1},
          %{phase: :active}
        )

        {:error, :auth_failed, state}

      {:error, reason} ->
        {:error, reason, state}

      false ->
        {:error, :invalid_packet, state}
    end
  end

  defp process_envelope(%SessionState{} = state, %Envelope{} = envelope, sequence_ref) do
    case envelope.payload do
      %Payload.Data{} = payload ->
        handle_data_payload(state, envelope.stream_id, payload, sequence_ref)

      %Payload.Ack{} = payload ->
        clear_outbound_acknowledged(state, payload.ack_ranges)

      %Payload.Control{} = payload ->
        handle_control_payload(state, envelope.stream_id, payload)

      %Payload.Keepalive{} ->
        %SessionState{state | last_keepalive_at_ms: System.monotonic_time(:millisecond)}

      %Payload.Capability{} = payload ->
        %SessionState{
          state
          | capability_snapshot: %{type: payload.capability_type, body: payload.body}
        }

      %Payload.Error{} = payload ->
        handle_error_payload(state, envelope.stream_id, payload)
    end
  end

  defp handle_data_payload(%SessionState{} = state, stream_id, payload, sequence_ref) do
    priority = inbound_priority(stream_id)

    with {:ok, state} <- ensure_stream_admitted(state, stream_id, priority) do
      state = put_pending_ack(state, sequence_ref)

      case Reassembly.insert(
             state.reassembly,
             stream_id,
             payload.fragment_id,
             payload.fragment_offset,
             payload.payload_bytes,
             payload.fragment_length,
             priority
           ) do
        {:ok, reassembly, {:complete, assembled}} ->
          state.upload_sink.deliver(state.session_ref, stream_id, assembled, %{
            priority: priority,
            epoch_ref: state.epoch_ref,
            mesh_traffic_secret: state.mesh_traffic_secret,
            mesh_nonce_base: state.mesh_nonce_base
          })

          :telemetry.execute(
            [:saffron_server, :stream, :bytes_received],
            %{value: byte_size(assembled)},
            %{priority: priority}
          )

          state
          |> put_stream_bytes_received(stream_id, byte_size(payload.payload_bytes))
          |> Map.put(:reassembly, reassembly)

        {:ok, reassembly, {:incomplete, _group}} ->
          state
          |> put_stream_bytes_received(stream_id, byte_size(payload.payload_bytes))
          |> Map.put(:reassembly, reassembly)

        {:error, :reassembly_budget_exceeded} ->
          build_degraded_state(state, :interactive)
      end
    else
      {:error, :stream_limit_reached} ->
        enqueue_protocol_error(state, stream_id, 16, "stream_limit_reached")

      {:error, :background_streams_exhausted} ->
        enqueue_protocol_error(state, stream_id, 17, "background_streams_exhausted")
    end
  end

  defp handle_control_payload(%SessionState{} = state, stream_id, %Payload.Control{} = payload) do
    case payload.control_type do
      @control_close_request ->
        state
        |> maybe_enter_closing(:close_request)
        |> ensure_close_grace_timer()

      @control_stream_reset ->
        put_stream_state(state, stream_id, :reset)

      _ ->
        enqueue_protocol_error(state, stream_id, 18, "unsupported_control")
    end
  end

  defp handle_error_payload(%SessionState{} = state, stream_id, %Payload.Error{}) do
    if stream_id > 0 do
      put_stream_state(state, stream_id, :reset)
    else
      state
    end
  end

  defp build_next_response(%SessionState{} = state) do
    case ResponseScheduler.next_response(state) do
      {:ack, ack_ranges, next_state} ->
        case encode_envelope(next_state, :ack, ack_ranges) do
          {:ok, packet, final_state} ->
            if packet_fits_current_path?(packet, final_state) do
              {{:payload, packet}, record_path_success(final_state, packet)}
            else
              {:empty, record_path_failure(final_state)}
            end

          _ ->
            {:empty, next_state}
        end

      {:item, item, next_state} ->
        case encode_item(next_state, item) do
          {:ok, packet, final_state} ->
            if packet_fits_current_path?(packet, final_state) do
              final_state =
                final_state
                |> record_outbound_message(item)
                |> record_path_success(packet)

              {{:payload, packet}, final_state}
            else
              {:empty, record_path_failure(restore_deferred_item(final_state, item))}
            end

          _ ->
            {:empty, next_state}
        end

      :empty ->
        if state.gateway_state == :closing do
          {:empty, maybe_force_expired(state)}
        else
          {:empty, state}
        end
    end
  end

  defp encode_item(%SessionState{} = state, %DownlinkItem{} = item) do
    if item.message_class == :data and
         map_size(state.outbound_inflight) >= state.profile.streams.max_inflight_fragments do
      {:error, :max_inflight_fragments_reached}
    else
      state =
        case ensure_stream_admitted(state, item.stream_id, outbound_priority(item)) do
          {:ok, next_state} -> next_state
          {:error, _reason} -> state
        end

      payload =
        case item.message_class do
          :data ->
            %Payload.Data{
              fragment_id: state.send_sequence,
              fragment_offset: 0,
              fragment_length: byte_size(item.payload),
              ack_ranges: [],
              payload_bytes: item.payload
            }

          :control ->
            %Payload.Control{
              control_type: item.control_type,
              control_flags: item.control_flags,
              body: item.payload
            }

          :error ->
            %Payload.Error{error_code: item.error_code, detail: item.payload}

          :keepalive ->
            %Payload.Keepalive{body: item.payload}
        end

      encode_envelope(state, item.message_class, payload, item.body_flags, item.stream_id)
    end
  end

  defp encode_envelope(%SessionState{} = state, :ack, ack_ranges) do
    encode_envelope(state, :ack, %Payload.Ack{ack_ranges: ack_ranges, hints: <<>>}, 0, 0)
  end

  defp encode_envelope(%SessionState{} = state, message_class, payload, body_flags, stream_id) do
    envelope = %Envelope{
      visible_header: %Envelope.VisibleHeader{
        version: Envelope.version(),
        message_class: message_class,
        header_flags: %{
          more_fragments_hint: false,
          ack_present_hint: message_class == :ack,
          control_urgent_hint: message_class in [:control, :error]
        },
        session_ref: state.session_ref,
        epoch_ref: state.epoch_ref,
        sequence_ref: state.send_sequence
      },
      body_flags: body_flags,
      stream_id: stream_id,
      body_length: nil,
      payload: payload
    }

    nonce =
      Crypto.nonce_from_epoch_sequence(state.nonce_base_g2c, state.epoch_ref, state.send_sequence)

    with {:ok, packet} <- Envelope.encrypt(envelope, state.traffic_secret_g2c, nonce) do
      {:ok, packet, %SessionState{state | send_sequence: state.send_sequence + 1}}
    end
  end

  defp normalize_downlink_item(%DownlinkItem{} = item), do: {:ok, item}

  defp normalize_downlink_item(item) when is_map(item) do
    priority = Map.get(item, :priority, :foreground)
    stream_id = Map.get(item, :stream_id, 1)
    payload = Map.get(item, :payload, <<>>)
    message_class = Map.get(item, :message_class, :data)

    if priority in [:control, :interactive, :foreground, :background] and
         message_class in [:data, :control, :error, :keepalive] and is_binary(payload) do
      {:ok,
       %DownlinkItem{
         priority: priority,
         message_class: message_class,
         stream_id: stream_id,
         payload: payload,
         body_flags: Map.get(item, :body_flags, 0),
         control_type: Map.get(item, :control_type, 0),
         control_flags: Map.get(item, :control_flags, 0),
         error_code: Map.get(item, :error_code, 0)
       }}
    else
      {:error, :invalid_downlink_item}
    end
  end

  defp normalize_downlink_item(_item), do: {:error, :invalid_downlink_item}

  defp enqueue_item(%SessionState{} = state, %DownlinkItem{} = item) do
    case queue_key(item.priority) do
      :background ->
        queue_with_limit(state, item, :background, background_limits(state))

      :interactive ->
        state = maybe_shed_background(state)
        queue_with_limit(state, item, :interactive, interactive_limits(state))

      :foreground ->
        state = maybe_shed_background(state)
        queue_with_limit(state, item, :foreground, interactive_limits(state))

      :control ->
        state = maybe_shed_background(state)
        queue_with_limit(state, item, :control, control_limits(state))
    end
  end

  defp queue_with_limit(
         %SessionState{} = state,
         %DownlinkItem{} = item,
         queue_name,
         {max_items, max_bytes}
       ) do
    queue = Map.fetch!(state, queue_field(queue_name))
    queue_bytes = Map.fetch!(state.queue_bytes, queue_name)
    item_bytes = DownlinkItem.size(item)

    if length(queue) + 1 <= max_items and queue_bytes + item_bytes <= max_bytes do
      queue = queue ++ [item]
      queue_bytes_map = Map.put(state.queue_bytes, queue_name, queue_bytes + item_bytes)

      {:ok,
       Map.put(
         %SessionState{state | queue_bytes: queue_bytes_map},
         queue_field(queue_name),
         queue
       )}
    else
      :telemetry.execute(
        [:saffron_server, :transport, :queue_overflow],
        %{count: 1},
        %{queue_class: queue_name}
      )

      {:error, :queue_overflow}
    end
  end

  defp maybe_shed_background(%SessionState{} = state) do
    if state.background_queue == [] do
      state
    else
      %SessionState{
        state
        | background_queue: [],
          queue_bytes: Map.put(state.queue_bytes, :background, 0)
      }
    end
  end

  defp build_degraded_state(%SessionState{} = state, _queue_class) do
    {:ok, transition} = GatewayStateMachine.transition(:active, :repeated_path_starvation, %{})

    %SessionState{
      state
      | gateway_state: transition.to,
        queue_pressure_events: state.queue_pressure_events + 1
    }
  end

  defp maybe_restore_active(%SessionState{gateway_state: :degraded} = state) do
    {:ok, transition} =
      GatewayStateMachine.transition(:degraded, :healthy_request_opportunities_return, %{})

    %SessionState{state | gateway_state: transition.to}
  end

  defp maybe_restore_active(%SessionState{} = state), do: state

  defp mark_valid_authenticated_message(%SessionState{} = state) do
    {:ok, transition} =
      GatewayStateMachine.transition(state.gateway_state, :valid_authenticated_message, %{})

    cancel_timer(state.close_grace_timer_ref)

    %SessionState{
      state
      | gateway_state: transition.to,
        last_client_activity_ms: System.monotonic_time(:millisecond),
        close_grace_timer_ref: nil
    }
  rescue
    _ -> state
  end

  defp put_pending_ack(%SessionState{} = state, sequence_ref) do
    %SessionState{
      state
      | pending_ack_ranges: [%AckRange{range_start_delta: sequence_ref, range_length: 1}]
    }
  end

  defp build_error_response(%SessionState{} = state, reason) do
    item = %DownlinkItem{
      priority: :control,
      message_class: :error,
      stream_id: 0,
      payload: Atom.to_string(reason),
      error_code: error_code(reason)
    }

    case encode_item(state, item) do
      {:ok, packet, next_state} -> {{:payload, packet}, next_state}
      _ -> {:empty, state}
    end
  end

  defp attach_request_path(%SessionState{} = state, %RequestContext{} = request) do
    path_id = {request.source_ip || :unknown, request.source_port || 0}
    path_state = Map.get(state.path_states, path_id, default_path_state(path_id))

    %SessionState{
      state
      | current_path_id: path_id,
        current_fragment_budget: path_state.fragment_budget,
        path_states: Map.put_new(state.path_states, path_id, path_state)
    }
  end

  defp default_path_state(path_id) do
    usable_payload_budget =
      FragmentBudget.conservative_payload_budget(1024, 220, 32, 16, 64)

    %PathState{
      path_id: path_id,
      budget_class: :b3,
      fragment_budget:
        FragmentBudget.choose_fragment_budget(:b3, :steady, :low, false, usable_payload_budget),
      health_score: 1.0
    }
  end

  defp packet_fits_current_path?(packet, %SessionState{current_fragment_budget: nil}),
    do: byte_size(packet) <= 1024

  defp packet_fits_current_path?(packet, %SessionState{current_fragment_budget: budget}),
    do: byte_size(packet) <= budget

  defp record_path_success(%SessionState{current_path_id: nil} = state, _packet), do: state

  defp record_path_success(%SessionState{} = state, packet) do
    path_id = state.current_path_id
    %PathState{} = path_state = Map.fetch!(state.path_states, path_id)
    successes = path_state.successes + 1

    next_class =
      if(rem(successes, 4) == 0,
        do: FragmentBudget.upgrade(path_state.budget_class),
        else: path_state.budget_class
      )

    updated = %PathState{
      path_state
      | successes: successes,
        budget_class: next_class,
        fragment_budget: choose_fragment_budget(next_class, state, byte_size(packet)),
        health_score: min(path_state.health_score + 0.05, 1.0)
    }

    %SessionState{
      state
      | path_states: Map.put(state.path_states, path_id, updated),
        current_fragment_budget: updated.fragment_budget
    }
  end

  defp record_path_failure(%SessionState{current_path_id: nil} = state), do: state

  defp record_path_failure(%SessionState{} = state) do
    path_id = state.current_path_id
    %PathState{} = path_state = Map.fetch!(state.path_states, path_id)
    next_class = FragmentBudget.downgrade(path_state.budget_class)

    updated = %PathState{
      path_state
      | failures: path_state.failures + 1,
        budget_class: next_class,
        fragment_budget: choose_fragment_budget(next_class, state, 0),
        health_score: max(path_state.health_score - 0.15, 0.0)
    }

    %SessionState{
      state
      | path_states: Map.put(state.path_states, path_id, updated),
        current_fragment_budget: updated.fragment_budget
    }
  end

  defp choose_fragment_budget(budget_class, %SessionState{} = state, _packet_size) do
    usable_payload_budget =
      FragmentBudget.conservative_payload_budget(1024, 220, 32, 16, 64)

    queue_pressure =
      cond do
        state.gateway_state == :degraded -> :high
        state.queue_bytes.background > 0 -> :normal
        true -> :low
      end

    FragmentBudget.choose_fragment_budget(
      budget_class,
      state.mode,
      queue_pressure,
      map_size(state.outbound_inflight) >= state.profile.streams.max_inflight_fragments,
      usable_payload_budget
    )
  end

  defp ensure_stream_admitted(%SessionState{} = state, stream_id, priority) do
    if Map.has_key?(state.stream_table, stream_id) do
      {:ok, state}
    else
      active_streams =
        state.stream_table
        |> Map.values()
        |> Enum.count(&(&1.state in [:open, :half_closed_local, :half_closed_remote]))

      background_streams =
        state.stream_table
        |> Map.values()
        |> Enum.count(
          &(&1.priority == :background and
              &1.state in [:open, :half_closed_local, :half_closed_remote])
        )

      non_control_limit =
        max(
          state.profile.streams.active_streams - state.profile.streams.reserved_control_streams,
          0
        )

      cond do
        priority == :background and background_streams >= state.profile.streams.background_streams ->
          {:error, :background_streams_exhausted}

        priority != :control and active_streams >= non_control_limit ->
          {:error, :stream_limit_reached}

        active_streams >= state.profile.streams.active_streams ->
          {:error, :stream_limit_reached}

        true ->
          stream = %Stream{stream_id: stream_id, state: :open, priority: priority}

          {:ok,
           %SessionState{state | stream_table: Map.put(state.stream_table, stream_id, stream)}}
      end
    end
  end

  defp put_stream_bytes_received(%SessionState{} = state, stream_id, byte_count) do
    stream =
      case Map.get(state.stream_table, stream_id) do
        nil ->
          %Stream{
            stream_id: stream_id,
            state: :open,
            priority: inbound_priority(stream_id),
            bytes_received: byte_count
          }

        %Stream{} = stream ->
          %Stream{stream | bytes_received: stream.bytes_received + byte_count}
      end

    %SessionState{state | stream_table: Map.put(state.stream_table, stream_id, stream)}
  end

  defp put_stream_bytes_sent(%SessionState{} = state, stream_id, byte_count, priority) do
    stream =
      case Map.get(state.stream_table, stream_id) do
        nil ->
          %Stream{stream_id: stream_id, state: :open, priority: priority, bytes_sent: byte_count}

        %Stream{} = stream ->
          %Stream{stream | bytes_sent: stream.bytes_sent + byte_count}
      end

    %SessionState{state | stream_table: Map.put(state.stream_table, stream_id, stream)}
  end

  defp put_stream_state(%SessionState{} = state, stream_id, new_state) do
    stream =
      case Map.get(state.stream_table, stream_id) do
        nil ->
          %Stream{stream_id: stream_id, state: new_state, priority: inbound_priority(stream_id)}

        %Stream{} = stream ->
          %Stream{stream | state: new_state}
      end

    %SessionState{state | stream_table: Map.put(state.stream_table, stream_id, stream)}
  end

  defp clear_outbound_acknowledged(%SessionState{} = state, ack_ranges) do
    {:ok, acknowledged} = AckRangeSet.acknowledged_sequences(0, ack_ranges)

    inflight =
      state.outbound_inflight
      |> Enum.reject(fn {sequence_ref, _meta} -> MapSet.member?(acknowledged, sequence_ref) end)
      |> Map.new()

    %SessionState{state | outbound_inflight: inflight}
  end

  defp record_outbound_message(%SessionState{} = state, %DownlinkItem{} = item) do
    sequence_ref = state.send_sequence - 1
    priority = outbound_priority(item)

    state
    |> Map.put(
      :outbound_inflight,
      Map.put(state.outbound_inflight, sequence_ref, %{
        stream_id: item.stream_id,
        message_class: item.message_class,
        priority: priority
      })
    )
    |> put_stream_bytes_sent(item.stream_id, byte_size(item.payload), priority)
  end

  defp restore_deferred_item(%SessionState{} = state, %DownlinkItem{} = item) do
    queue = [item | Map.fetch!(state, queue_field(queue_key(item.priority)))]
    byte_size_delta = DownlinkItem.size(item)

    %SessionState{
      state
      | queue_bytes:
          Map.put(
            state.queue_bytes,
            queue_key(item.priority),
            Map.fetch!(state.queue_bytes, queue_key(item.priority)) + byte_size_delta
          )
    }
    |> Map.put(queue_field(queue_key(item.priority)), queue)
  end

  defp enqueue_protocol_error(%SessionState{} = state, stream_id, error_code, detail) do
    {:ok, next_state} =
      enqueue_item(state, %DownlinkItem{
        priority: :control,
        message_class: :error,
        stream_id: stream_id,
        payload: detail,
        error_code: error_code
      })

    next_state
  rescue
    _ -> state
  end

  defp maybe_enter_closing(%SessionState{gateway_state: :closing} = state, reason) do
    %SessionState{state | close_reason: reason}
  end

  defp maybe_enter_closing(%SessionState{} = state, reason) do
    case GatewayStateMachine.transition(state.gateway_state, close_event(reason), %{}) do
      {:ok, transition} ->
        %SessionState{state | gateway_state: transition.to, close_reason: reason}

      {:error, :invalid_transition} ->
        %SessionState{state | close_reason: reason}
    end
  end

  defp ensure_close_grace_timer(%SessionState{close_grace_timer_ref: timer_ref} = state)
       when is_reference(timer_ref), do: state

  defp ensure_close_grace_timer(%SessionState{} = state) do
    timer_ref = Process.send_after(self(), :close_timeout, state.profile.timers.close_grace_ms)
    %SessionState{state | close_grace_timer_ref: timer_ref}
  end

  defp maybe_force_expired(%SessionState{} = state) do
    case GatewayStateMachine.transition(:closing, :close_timeout, %{}) do
      {:ok, transition} ->
        %SessionState{
          state
          | gateway_state: transition.to,
            control_queue: [],
            interactive_queue: [],
            foreground_queue: [],
            background_queue: [],
            queue_bytes: %{control: 0, interactive: 0, foreground: 0, background: 0},
            outbound_inflight: %{}
        }

      _ ->
        state
    end
  end

  defp schedule_credential_expiry(%SessionState{} = state) do
    remaining_ms = max((state.credential_expires_at_unix - System.system_time(:second)) * 1000, 0)
    timer_ref = Process.send_after(self(), :credential_expiry, remaining_ms)
    %SessionState{state | credential_expiry_timer_ref: timer_ref}
  end

  defp cancel_timer(timer_ref) when is_reference(timer_ref), do: Process.cancel_timer(timer_ref)
  defp cancel_timer(_timer_ref), do: :ok

  defp inbound_priority(0), do: :control
  defp inbound_priority(stream_id) when stream_id <= 1, do: :interactive
  defp inbound_priority(_stream_id), do: :background

  defp outbound_priority(%DownlinkItem{priority: :foreground}), do: :interactive
  defp outbound_priority(%DownlinkItem{priority: priority}), do: priority

  defp control_limits(%SessionState{} = state) do
    {state.profile.queues.control_queue_items, state.profile.queues.control_queue_bytes}
  end

  defp interactive_limits(%SessionState{} = state) do
    {state.profile.queues.interactive_queue_items, state.profile.queues.interactive_queue_bytes}
  end

  defp background_limits(%SessionState{} = state) do
    {state.profile.queues.background_queue_items, state.profile.queues.background_queue_bytes}
  end

  defp queue_key(priority), do: priority
  defp queue_field(:control), do: :control_queue
  defp queue_field(:interactive), do: :interactive_queue
  defp queue_field(:foreground), do: :foreground_queue
  defp queue_field(:background), do: :background_queue

  defp maybe_mark_non_renewable(%SessionState{} = state, reason) do
    if state.renewable? do
      %SessionState{state | renewable?: false, renewal_block_reason: reason}
    else
      state
    end
  end

  defp close_event(:credential_expiry), do: :credential_expiry
  defp close_event(_reason), do: :close_request

  defp error_code(:duplicate), do: 1
  defp error_code(:too_old), do: 2
  defp error_code(:auth_failed), do: 3
  defp error_code(:epoch_mismatch), do: 4
  defp error_code(_reason), do: 255
end

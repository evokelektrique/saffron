defmodule SaffronServer.Gateway.DnsListener do
  @moduledoc """
  Owner-gateway ingress listener.

  The runtime remains a bounded UDP DNS listener today, but concrete carrier and
  fronting details are delegated through the ingress adapter boundary.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.Envelope
  alias SaffronServer.Gateway.{CarrierAssembly, Coordinator, IngressAdapter, RequestContext}

  @default_window_ms 10_000
  @default_source_request_limit 64
  @default_source_malformed_limit 8
  @default_source_dampening_ms 30_000
  @default_source_entry_limit 1_024
  @default_global_active_source_limit 256

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec port() :: non_neg_integer()
  def port do
    status().port
  end

  @impl true
  def init(%Service{} = service) do
    adapter = IngressAdapter.impl(service)
    listener_config = adapter.listener_config(service)

    {:ok, socket} = :gen_udp.open(listener_config.port, listener_config.socket_opts)
    {:ok, {_ip, port}} = :inet.sockname(socket)

    {:ok,
     %{
       adapter: adapter,
       socket: socket,
       protocol: Map.get(listener_config, :protocol, :udp),
       port: port,
       bind_ip: listener_config.bind_ip,
       service: service,
       admission: %{
         window_ms: Map.get(service.opts, :ingress_window_ms, @default_window_ms),
         request_limit:
           Map.get(service.opts, :ingress_source_request_limit, @default_source_request_limit),
         malformed_limit:
           Map.get(
             service.opts,
             :ingress_source_malformed_limit,
             @default_source_malformed_limit
           ),
         dampening_ms:
           Map.get(service.opts, :ingress_source_dampening_ms, @default_source_dampening_ms),
         source_entry_limit:
           Map.get(service.opts, :ingress_source_entry_limit, @default_source_entry_limit),
         global_active_source_limit:
           Map.get(
             service.opts,
             :ingress_global_active_source_limit,
             @default_global_active_source_limit
           ),
         sources: %{},
         denied: %{malformed_input: 0, source_dampened: 0, global_overload: 0},
         total_requests: 0,
         dampened_sources: 0
       }
     }}
  end

  @impl true
  def handle_call(:status, _from, state) do
    adapter = Map.fetch!(state, :adapter)
    service = Map.fetch!(state, :service)
    adapter_status = apply(adapter, :status_fields, [service])

    {:reply,
     Map.merge(adapter_status, %{
       protocol: state.protocol,
       port: state.port,
       bind_ip: state.bind_ip,
       ingress_admission: admission_status(state.admission)
     }), state}
  end

  @impl true
  def handle_info({:udp, socket, ip, port, packet}, %{socket: socket} = state) do
    state = roll_admission_window(state, ip, port)
    adapter = Map.fetch!(state, :adapter)
    service = Map.fetch!(state, :service)

    {decision, request, state} =
      case apply(adapter, :decode_packet, [packet, service]) do
        :drop ->
          request = empty_request(ip, port)
          {:empty, request, maybe_reject_malformed(state, ip, port, request)}

        {:empty, request} ->
          request = attach_source(request, ip, port)
          {:empty, request, maybe_reject_malformed(state, ip, port, request)}

        {:fragment, %RequestContext{} = request, fragment} ->
          request = attach_source(request, ip, port)

          case allow_request(state, ip, port, request) do
            {:deny, next_state} ->
              {:empty, request, next_state}

            {:allow, next_state} ->
              decision =
                case CarrierAssembly.submit(fragment, request) do
                  {:ok, payload} ->
                    handle_assembled_payload(request, payload, state.service)

                  {:pending, _received, _total} ->
                    :empty
                end

              {decision, request, record_accept(next_state, ip, port)}
          end

        {:ok, request} ->
          request = attach_source(request, ip, port)

          case allow_request(state, ip, port, request) do
            {:deny, next_state} ->
              {:empty, request, next_state}

            {:allow, next_state} ->
              {Coordinator.handle_dns_request(request), request,
               record_accept(next_state, ip, port)}
          end
      end

    :ok =
      :gen_udp.send(
        socket,
        ip,
        port,
        apply(adapter, :encode_response, [request, decision, service])
      )

    {:noreply, state}
  end

  @impl true
  def handle_info({:udp_passive, socket}, %{socket: socket} = state) do
    :ok = :inet.setopts(socket, active: 100)
    {:noreply, state}
  end

  defp handle_assembled_payload(%RequestContext{} = request, payload, %Service{} = service)
       when is_binary(payload) do
    if byte_size(payload) <= max_dns_payload_bytes(service) do
      Coordinator.handle_dns_request(%RequestContext{request | payload: payload})
    else
      :telemetry.execute(
        [:saffron_server, :carrier, :parse_reject],
        %{count: 1},
        %{reason: :oversized}
      )

      :empty
    end
  end

  defp maybe_reject_malformed(state, ip, port, request) do
    case allow_request(state, ip, port, request) do
      {:allow, next_state} -> record_reject(next_state, ip, port, :malformed_input)
      {:deny, next_state} -> next_state
    end
  end

  defp allow_request(state, ip, port, %RequestContext{} = request) do
    source_key = source_key(ip, port)

    cond do
      source_dampened?(state.admission, source_key) ->
        {:deny, deny(state, :source_dampened)}

      global_overload?(state.admission, source_key) and not established_session_request?(request) ->
        {:deny, deny(state, :global_overload)}

      true ->
        {:allow, state}
    end
  end

  defp established_session_request?(%RequestContext{payload: payload}) when is_binary(payload) do
    case Envelope.decode_visible(payload) do
      {:ok, %Envelope.VisibleHeader{session_ref: session_ref}, _rest} ->
        Coordinator.lookup_session(session_ref) != nil

      _ ->
        false
    end
  end

  defp established_session_request?(_request), do: false

  defp roll_admission_window(%{admission: admission} = state, ip, port) do
    source_key = source_key(ip, port)
    now_ms = System.monotonic_time(:millisecond)

    sources =
      admission.sources
      |> Enum.reduce(%{}, fn {key, entry}, acc ->
        cond do
          entry.window_started_ms + admission.window_ms <= now_ms and
              dampened_elapsed?(entry, now_ms) ->
            acc

          entry.window_started_ms + admission.window_ms <= now_ms ->
            Map.put(acc, key, %{entry | window_started_ms: now_ms, requests: 0, malformed: 0})

          true ->
            Map.put(acc, key, entry)
        end
      end)
      |> maybe_trim_sources(admission.source_entry_limit, now_ms)
      |> Map.put_new_lazy(source_key, fn -> new_source_entry(now_ms) end)

    %{
      state
      | admission: %{
          admission
          | sources: sources,
            dampened_sources: count_dampened_sources(sources, now_ms)
        }
    }
  end

  defp record_accept(%{admission: admission} = state, ip, port) do
    now_ms = System.monotonic_time(:millisecond)
    source_key = source_key(ip, port)
    entry = Map.get(admission.sources, source_key, new_source_entry(now_ms))
    entry = %{entry | requests: entry.requests + 1, last_seen_ms: now_ms}
    sources = Map.put(admission.sources, source_key, entry)

    %{
      state
      | admission: %{admission | sources: sources, total_requests: admission.total_requests + 1}
    }
  end

  defp record_reject(%{admission: admission} = state, ip, port, denial_class) do
    now_ms = System.monotonic_time(:millisecond)
    source_key = source_key(ip, port)
    entry = Map.get(admission.sources, source_key, new_source_entry(now_ms))
    malformed = entry.malformed + 1

    entry =
      entry
      |> Map.put(:requests, entry.requests + 1)
      |> Map.put(:malformed, malformed)
      |> Map.put(:last_seen_ms, now_ms)
      |> maybe_dampen_source(admission, malformed, now_ms)

    sources = Map.put(admission.sources, source_key, entry)
    denied = Map.update(admission.denied, denial_class, 1, &(&1 + 1))

    :telemetry.execute(
      [:saffron_server, :gateway, :ingress_denied],
      %{count: 1},
      %{class: denial_class}
    )

    %{
      state
      | admission: %{
          admission
          | sources: sources,
            denied: denied,
            total_requests: admission.total_requests + 1,
            dampened_sources: count_dampened_sources(sources, now_ms)
        }
    }
  end

  defp deny(%{admission: admission} = state, denial_class) do
    denied = Map.update(admission.denied, denial_class, 1, &(&1 + 1))

    :telemetry.execute(
      [:saffron_server, :gateway, :ingress_denied],
      %{count: 1},
      %{class: denial_class}
    )

    %{state | admission: %{admission | denied: denied}}
  end

  defp attach_source(%RequestContext{} = request, ip, port) do
    %RequestContext{request | source_ip: ip, source_port: port}
  end

  defp empty_request(ip, port) do
    %RequestContext{
      dns_id: 0,
      rd: false,
      domain: ~c"invalid",
      query: :inet_dns.make_dns_query(domain: ~c"invalid", type: :txt, class: :in),
      source_ip: ip,
      source_port: port
    }
  end

  defp source_dampened?(admission, source_key) do
    now_ms = System.monotonic_time(:millisecond)

    case Map.get(admission.sources, source_key) do
      %{dampened_until_ms: dampened_until_ms} when is_integer(dampened_until_ms) ->
        dampened_until_ms > now_ms

      _ ->
        false
    end
  end

  defp global_overload?(admission, source_key) do
    not Map.has_key?(admission.sources, source_key) and
      map_size(admission.sources) >= admission.global_active_source_limit
  end

  defp maybe_dampen_source(entry, admission, malformed, now_ms) do
    if malformed >= admission.malformed_limit or entry.requests >= admission.request_limit do
      Map.put(entry, :dampened_until_ms, now_ms + admission.dampening_ms)
    else
      entry
    end
  end

  defp dampened_elapsed?(%{dampened_until_ms: nil}, _now_ms), do: true

  defp dampened_elapsed?(%{dampened_until_ms: dampened_until_ms}, now_ms),
    do: dampened_until_ms <= now_ms

  defp maybe_trim_sources(sources, limit, _now_ms) when map_size(sources) <= limit, do: sources

  defp maybe_trim_sources(sources, limit, _now_ms) do
    sources
    |> Enum.sort_by(fn {_key, entry} -> {entry.dampened_until_ms || 0, entry.last_seen_ms} end)
    |> Enum.take(-limit)
    |> Map.new()
    |> then(fn trimmed ->
      if map_size(trimmed) < limit do
        trimmed
      else
        trimmed
      end
    end)
  end

  defp new_source_entry(now_ms) do
    %{
      window_started_ms: now_ms,
      requests: 0,
      malformed: 0,
      dampened_until_ms: nil,
      last_seen_ms: now_ms
    }
  end

  defp count_dampened_sources(sources, now_ms) do
    Enum.count(sources, fn {_key, entry} ->
      is_integer(entry.dampened_until_ms) and entry.dampened_until_ms > now_ms
    end)
  end

  defp admission_status(admission) do
    %{
      window_ms: admission.window_ms,
      request_limit: admission.request_limit,
      malformed_limit: admission.malformed_limit,
      dampening_ms: admission.dampening_ms,
      active_sources: map_size(admission.sources),
      dampened_sources: admission.dampened_sources,
      denied: admission.denied,
      total_requests: admission.total_requests
    }
  end

  defp source_key(ip, port), do: {ip || :unknown, port || 0}

  defp max_dns_payload_bytes(%Service{} = service) do
    Map.get(service.opts, :max_dns_payload_bytes, 1_024)
  end
end

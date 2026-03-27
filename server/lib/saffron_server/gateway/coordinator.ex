defmodule SaffronServer.Gateway.Coordinator do
  @moduledoc """
  Owner-gateway coordinator for DNS ingress dispatch and active session lookup.
  """

  use GenServer

  alias SaffronServer.Bootstrap
  alias SaffronServer.Config
  alias SaffronServer.Config.Service
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Core.Envelope

  alias SaffronServer.Gateway.{
    DnsListener,
    PendingAuthStore,
    RequestContext,
    Selection,
    Session,
    SessionSupervisor
  }

  alias SaffronServer.SystemTables

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec handle_dns_request(RequestContext.t()) :: :empty | {:payload, binary()}
  def handle_dns_request(%RequestContext{} = request) do
    GenServer.call(__MODULE__, {:dns_request, request})
  end

  @spec lookup_session(non_neg_integer()) :: pid() | nil
  def lookup_session(session_ref) when is_integer(session_ref) and session_ref >= 0 do
    case :ets.lookup(SystemTables.session_index(), session_ref) do
      [{^session_ref, pid}] when is_pid(pid) -> pid
      _ -> nil
    end
  end

  @spec enqueue_downlink(non_neg_integer(), map() | struct()) :: :ok | {:error, atom()}
  def enqueue_downlink(session_ref, item) when is_integer(session_ref) and session_ref >= 0 do
    case lookup_session(session_ref) do
      nil -> {:error, :unknown_session}
      pid -> Session.enqueue_downlink(pid, item)
    end
  end

  @impl true
  def init(service) do
    {:ok,
     %{
       service: service,
       phase: :owner_gateway,
       started_at_ms: System.monotonic_time(:millisecond)
     }}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply,
     %{
       phase: state.phase,
       started_at_ms: state.started_at_ms,
       bootstrap_state: Config.current().bootstrap_state,
       gateway_selection: Selection.status(),
       listener: DnsListener.status(),
       pending_auth: PendingAuthStore.status(),
       sessions: SessionSupervisor.status()
     }, state}
  end

  def handle_call({:dns_request, %RequestContext{} = request}, _from, state) do
    response = route_request(request, state)
    {:reply, response, state}
  end

  defp route_request(%RequestContext{payload: payload} = request, state)
       when is_binary(payload) do
    :telemetry.execute(
      [:saffron_server, :path, :exchange_attempt],
      %{count: 1},
      %{path_id: :dns}
    )

    case lookup_active_session(payload) do
      {:ok, pid} ->
        Session.handle_client_packet(pid, request)

      :not_found ->
        establish_or_reject(request, state)
    end
  end

  defp lookup_active_session(payload) do
    case Envelope.decode_visible(payload) do
      {:ok, %Envelope.VisibleHeader{session_ref: session_ref}, _rest} ->
        case lookup_session(session_ref) do
          nil -> :not_found
          pid -> {:ok, pid}
        end

      _ ->
        :not_found
    end
  end

  defp establish_or_reject(%RequestContext{payload: payload} = request, state) do
    runtime = Config.current()
    upload_sink = Map.get(state.service.opts, :upload_sink, SaffronServer.Gateway.UploadSink.Noop)

    with :ok <- bootstrap_active(runtime),
         {:ok, _selected_gateway} <- Selection.selected_gateway(path_family: "dns-ingress") do
      case Establishment.parse_client_hello(payload) do
        {:ok, _client_hello} ->
          :telemetry.execute(
            [:saffron_server, :session, :setup_attempt],
            %{count: 1},
            %{profile: runtime.profile.id}
          )

          case PendingAuthStore.begin(
                 payload,
                 server_config(runtime, state.service),
                 {request.source_ip, request.source_port}
               ) do
            {:ok, gateway_hello_bytes} ->
              {:payload, gateway_hello_bytes}

            {:error, _reason} ->
              Selection.report_failure(Map.fetch!(state.service.opts, :gateway_id))

              :telemetry.execute(
                [:saffron_server, :session, :setup_failure],
                %{count: 1},
                %{profile: runtime.profile.id}
              )

              :empty
          end

        {:error, _reason} ->
          case PendingAuthStore.complete(payload) do
            {:ok, result} ->
              if SessionSupervisor.can_start_more?(
                   Map.get(state.service.opts, :max_sessions, 128)
                 ) and
                   bootstrap_active(Config.current()) == :ok and
                   not Config.Provider.authorization_revoked?(
                     result.authorization_object.revocation_handle
                   ) do
                {:ok, _pid} =
                  SessionSupervisor.start_session(result, runtime.profile, upload_sink)

                Selection.report_establishment_success(
                  Map.fetch!(state.service.opts, :gateway_id)
                )

                :telemetry.execute(
                  [:saffron_server, :session, :setup_success],
                  %{count: 1},
                  %{profile: runtime.profile.id}
                )

                {:payload, result.gateway_finish_bytes}
              else
                if not SessionSupervisor.can_start_more?(
                     Map.get(state.service.opts, :max_sessions, 128)
                   ) do
                  :telemetry.execute([:saffron_server, :quota, :denied], %{count: 1}, %{
                    surface: :session_creation,
                    reason: :session_limit
                  })
                end

                Selection.report_failure(Map.fetch!(state.service.opts, :gateway_id))

                :telemetry.execute(
                  [:saffron_server, :session, :setup_failure],
                  %{count: 1},
                  %{profile: runtime.profile.id}
                )

                :empty
              end

            {:error, _reason} ->
              :empty
          end
      end
    else
      {:error, _reason} ->
        :empty

      error ->
        case error do
          {:error, _reason} -> :empty
          _ -> :empty
        end
    end
  end

  defp bootstrap_active(%{bootstrap_state: :active}), do: :ok
  defp bootstrap_active(%{bootstrap_state: :stale}), do: {:error, :bootstrap_stale}
  defp bootstrap_active(%{bootstrap_state: :revoked}), do: {:error, :bootstrap_revoked}
  defp bootstrap_active(_runtime), do: {:error, :bootstrap_inactive}

  defp server_config(runtime, service) do
    gateway_id = Map.fetch!(service.opts, :gateway_id)

    %Establishment.ServerConfig{
      version: Map.get(service.opts, :version, 1),
      suite_id: Map.get(service.opts, :suite_id, 1),
      gateway_id: gateway_id,
      gateway_key_id: Map.fetch!(service.opts, :gateway_key_id),
      gateway_seed: Map.fetch!(service.opts, :gateway_seed),
      issuer_scope: Map.fetch!(service.opts, :issuer_scope),
      issuer_key_id: Map.fetch!(service.opts, :issuer_key_id),
      issuer_public_key: Map.fetch!(service.opts, :issuer_public_key),
      service_id: runtime.node.service_id,
      trust_binding: trust_binding(runtime.bootstrap, service, runtime.node.service_id),
      initial_epoch_ref: Map.get(service.opts, :initial_epoch_ref, 1),
      recovery_allowed: Map.get(service.opts, :recovery_allowed, true)
    }
  end

  defp trust_binding(%Bootstrap{} = bootstrap, %Service{} = service, service_id) do
    gateway_id = Map.fetch!(service.opts, :gateway_id)
    issuer_key_id = Map.fetch!(service.opts, :issuer_key_id)
    issuer_scope = Map.fetch!(service.opts, :issuer_scope)

    {:ok, gateway_record} = Bootstrap.gateway_record(bootstrap, gateway_id, service_id)

    %Establishment.TrustBinding{
      gateway_id: gateway_id,
      service_id: service_id,
      issuer_scope: issuer_scope,
      issuer_key_id: issuer_key_id,
      issuer_public_key: Map.fetch!(service.opts, :issuer_public_key),
      bootstrap_record_id: Bootstrap.record_id(bootstrap),
      bootstrap_subject_id: Bootstrap.subject_id(bootstrap),
      gateway_record: gateway_record
    }
  end
end

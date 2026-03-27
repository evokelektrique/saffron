defmodule SaffronServer.Config do
  @moduledoc """
  Loads and validates runtime configuration for the server application.
  """

  import Bitwise

  alias SaffronServer.Bootstrap

  alias SaffronServer.Config.{
    Cluster,
    Metrics,
    Node,
    OperatorState,
    Profile,
    Provider,
    Runtime,
    Service
  }

  @type posture :: :prototype | :production

  @type env_key ::
          :node
          | :bootstrap
          | :cluster
          | :operator_state
          | :profile
          | :metrics
          | :gateway
          | :mesh
          | :exit
          | :simulation

  @spec load!(keyword()) :: Runtime.t()
  def load!(opts \\ []) do
    posture = load_posture!()
    node = load_node!()
    gateway = load_service!(:gateway, posture)
    bootstrap = load_bootstrap!(posture, node, gateway, opts)
    profile = load_profile!(bootstrap)

    runtime = %Runtime{
      posture: posture,
      node: node,
      bootstrap: bootstrap,
      bootstrap_state: :active,
      cluster: load_cluster!(posture),
      operator_state: load_operator_state!(posture),
      profile: profile,
      metrics: load_metrics!(posture),
      gateway: align_gateway_service!(gateway, bootstrap, node),
      mesh: load_service!(:mesh, posture),
      exit: load_service!(:exit, posture),
      simulation: load_service!(:simulation, posture)
    }

    validate_runtime_posture!(runtime)
  end

  @spec current() :: Runtime.t()
  def current do
    case Process.whereis(Provider) do
      nil -> load!()
      _pid -> Provider.current()
    end
  end

  @spec posture() :: posture()
  def posture do
    current().posture
  end

  defp load_posture! do
    case Application.get_env(:saffron_server, :posture, :production) do
      posture when posture in [:prototype, :production] ->
        posture

      value ->
        raise ArgumentError,
              "invalid runtime posture #{inspect(value)}; expected :prototype or :production"
    end
  end

  @spec load_profile!(Bootstrap.t()) :: Profile.t()
  def load_profile!(%Bootstrap{} = bootstrap) do
    configured_profile =
      case Application.get_env(:saffron_server, :profile) do
        nil -> Bootstrap.profile_default_id(bootstrap)
        profile_id -> profile_id
      end

    effective_profile =
      if Map.get(bootstrap.payload.feature_flags, "force_conservative_profile", false) do
        :p_scarce
      else
        configured_profile
      end

    profile = Profile.preset!(effective_profile)

    if Bootstrap.profile_allowed?(bootstrap, profile.id) do
      profile
    else
      raise ArgumentError,
            "configured profile #{inspect(effective_profile)} is not allowed by bootstrap policy"
    end
  end

  defp load_node! do
    values =
      :saffron_server
      |> Application.get_env(:node, [])
      |> Enum.into(%{})

    %Node{
      role: validate_role!(Map.get(values, :role, :owner)),
      name: validate_string!(Map.get(values, :name, "owner-local"), :name),
      service_id: validate_string!(Map.get(values, :service_id, "main-network"), :service_id)
    }
  end

  defp load_bootstrap!(posture, %Node{} = node, %Service{} = gateway, opts)
       when posture in [:prototype, :production] do
    values =
      :saffron_server
      |> Application.get_env(:bootstrap, [])
      |> Enum.into(%{})

    strict_bootstrap =
      validate_boolean!(
        Map.get(values, :strict_bootstrap, posture == :production),
        :strict_bootstrap
      )

    issuer_seed =
      case Map.get(values, :issuer_seed_hex) do
        nil -> Map.get(gateway.opts, :issuer_seed)
        value -> decode_hex32!(value, :bootstrap_issuer_seed_hex)
      end

    source =
      case bootstrap_source(values, opts) do
        {:explicit, source} ->
          source

        :implicit_default when strict_bootstrap ->
          raise ArgumentError,
                "strict_bootstrap requires operator-supplied bootstrap input via :path, :canonical_json, :record, or :uri"

        :implicit_default when posture == :production ->
          raise ArgumentError,
                "production posture requires explicit bootstrap input via :path, :canonical_json, :record, or :uri"

        :implicit_default ->
          default_bootstrap_record(node, gateway, values)
      end

    trust_signers = bootstrap_trust_signers(values, gateway)

    Bootstrap.from_source!(source,
      issuer_seed: issuer_seed,
      issuer_signer_id:
        Map.get(
          values,
          :trusted_signer_id,
          Map.get(values, :bootstrap_issuer_id, "saffron-operator-a")
        ),
      issuer_key_id:
        Map.get(values, :trusted_key_id, Map.get(gateway.opts, :issuer_key_id, "issuer-01")),
      trusted_signers: trust_signers,
      require_gateway_id: Map.fetch!(gateway.opts, :gateway_id),
      require_service_id: node.service_id,
      require_carrier: "dns-encrypted",
      require_issuer_scope:
        Map.get(
          gateway.opts,
          :issuer_scope,
          Map.get(values, :bootstrap_issuer_id, "saffron-operator-a")
        )
    )
  end

  defp bootstrap_override_source(opts) when is_list(opts) do
    case Keyword.get(opts, :bootstrap_override) do
      nil -> :no_override
      {:uri, value} when is_binary(value) -> {:explicit, value}
      {:path, value} when is_binary(value) -> {:explicit, File.read!(value)}
      {:canonical_json, value} when is_binary(value) -> {:explicit, value}
      {:record, value} when is_map(value) -> {:explicit, value}
      value when is_binary(value) -> {:explicit, value}
      value when is_map(value) -> {:explicit, value}
      _ -> raise ArgumentError, "unsupported bootstrap_override"
    end
  end

  defp bootstrap_source(values, opts) do
    case bootstrap_override_source(opts) do
      :no_override ->
        do_bootstrap_source(values)

      other ->
        other
    end
  end

  defp do_bootstrap_source(values) do
    cond do
      is_binary(Map.get(values, :uri)) ->
        {:explicit, Map.fetch!(values, :uri)}

      is_binary(Map.get(values, :path)) ->
        {:explicit,
         values
         |> Map.fetch!(:path)
         |> File.read!()}

      is_binary(Map.get(values, :canonical_json)) ->
        {:explicit, Map.fetch!(values, :canonical_json)}

      match?(%{}, Map.get(values, :record)) ->
        {:explicit, Map.fetch!(values, :record)}

      true ->
        :implicit_default
    end
  end

  defp load_cluster!(posture) when posture in [:prototype, :production] do
    values =
      :saffron_server
      |> Application.get_env(:cluster, [])
      |> Enum.into(%{})

    topologies = Map.get(values, :topologies, [])

    unless is_list(topologies) do
      raise ArgumentError, "cluster topologies must be a list"
    end

    %Cluster{
      enabled:
        validate_boolean!(
          Map.get(values, :enabled, posture == :prototype),
          :cluster_enabled
        ),
      topologies: topologies
    }
  end

  defp load_operator_state!(posture) when posture in [:prototype, :production] do
    values =
      :saffron_server
      |> Application.get_env(:operator_state, [])
      |> Enum.into(%{})

    enabled =
      validate_boolean!(
        Map.get(values, :enabled, posture == :production),
        :operator_state_enabled
      )

    dir =
      values
      |> Map.get(
        :dir,
        if(posture == :production, do: "/var/lib/saffron/operator_state", else: nil)
      )
      |> validate_optional_string!(:operator_state_dir)

    %OperatorState{
      enabled: enabled,
      dir: dir,
      snapshot_file:
        validate_short_string!(
          Map.get(values, :snapshot_file, "operator_state.json"),
          :operator_state_snapshot_file
        ),
      events_file:
        validate_short_string!(
          Map.get(values, :events_file, "operator_events.jsonl"),
          :operator_state_events_file
        ),
      max_events:
        normalize_positive_integer!(
          Map.get(values, :max_events, 1_024),
          :operator_state_max_events
        )
    }
  end

  defp load_metrics!(posture) do
    values =
      :saffron_server
      |> Application.get_env(:metrics, [])
      |> Enum.into(%{})

    %Metrics{
      enabled: validate_boolean!(Map.get(values, :enabled, true), :metrics_enabled),
      snapshot_enabled:
        validate_boolean!(
          Map.get(values, :snapshot_enabled, posture == :production),
          :metrics_snapshot_enabled
        ),
      snapshot_path:
        values
        |> Map.get(
          :snapshot_path,
          if(posture == :production,
            do: "/var/lib/saffron/operator_state/metrics_snapshot.json",
            else: nil
          )
        )
        |> validate_optional_string!(:metrics_snapshot_path),
      snapshot_interval_ms:
        normalize_positive_integer!(
          Map.get(values, :snapshot_interval_ms, 15_000),
          :metrics_snapshot_interval_ms
        )
    }
  end

  defp load_service!(key, posture) when key in [:gateway, :mesh, :exit, :simulation] do
    values =
      :saffron_server
      |> Application.get_env(key, [])
      |> Enum.into(%{})

    opts =
      case key do
        :gateway -> normalize_gateway_opts!(Map.drop(values, [:enabled]), posture)
        :mesh -> normalize_mesh_opts!(Map.drop(values, [:enabled]), posture)
        :exit -> normalize_exit_opts!(Map.drop(values, [:enabled]), posture)
        _ -> Map.drop(values, [:enabled])
      end

    %Service{
      name: key,
      enabled:
        validate_boolean!(service_enabled_default(key, values, posture), :"#{key}_enabled"),
      opts: opts
    }
  end

  defp service_enabled_default(:simulation, values, posture) do
    Map.get(values, :enabled, posture == :prototype)
  end

  defp service_enabled_default(key, values, _posture) do
    Map.get(values, :enabled, key != :exit)
  end

  defp normalize_gateway_opts!(values, posture) when posture in [:prototype, :production] do
    alias SaffronServer.Core.Crypto

    {gateway_seed, gateway_seed_source_kind} =
      secret_material!(
        values,
        :gateway_seed_source,
        :gateway_seed_hex,
        :gateway_seed_hex,
        posture,
        allow_hex_fallback?: posture == :prototype,
        default_hex: String.duplicate("12", 32),
        required?: posture == :production
      )

    {issuer_seed, issuer_seed_source_kind} =
      secret_material!(
        values,
        :issuer_seed_source,
        :issuer_seed_hex,
        :issuer_seed_hex,
        posture,
        allow_hex_fallback?: posture == :prototype,
        default_hex: String.duplicate("10", 32),
        required?: false
      )

    {issuer_public_key, issuer_seed_source_kind} =
      case {Map.get(values, :issuer_public_key_hex), issuer_seed, issuer_seed_source_kind} do
        {nil, issuer_seed, issuer_seed_source_kind} when is_binary(issuer_seed) ->
          {Crypto.ed25519_public_from_seed(issuer_seed), issuer_seed_source_kind}

        {nil, nil, _issuer_seed_source_kind} when posture == :prototype ->
          public_key =
            String.duplicate("10", 32)
            |> decode_hex32!(:issuer_seed_hex)
            |> Crypto.ed25519_public_from_seed()

          {public_key, :prototype_default}

        {value, _issuer_seed, _issuer_seed_source_kind} when is_binary(value) ->
          {decode_hex32!(value, :issuer_public_key_hex), :public_key_only}

        {nil, nil, _issuer_seed_source_kind} ->
          raise ArgumentError,
                "production posture requires issuer_public_key_hex or issuer_seed_source"
      end

    values
    |> Map.put_new(:bind_ip, {127, 0, 0, 1})
    |> Map.put_new(:port, 0)
    |> Map.put_new(:zone, "saffron.test")
    |> Map.put_new(:fronting_mode, if(posture == :prototype, do: :direct_udp, else: nil))
    |> Map.put_new(:fronting_public_udp_port, nil)
    |> Map.put_new(:fronting_tcp_capable, false)
    |> Map.put_new(:ingress_adapter, SaffronServer.Gateway.DnsAdapter)
    |> Map.put_new(:max_dns_payload_bytes, 1_024)
    |> Map.put_new(:qname_label_max, 48)
    |> Map.put_new(:pending_auth_limit, 32)
    |> Map.put_new(:max_sessions, 128)
    |> Map.put_new(:pending_auth_ttl_ms, 4_000)
    |> Map.put_new(:gateway_selection_cooldown_ms, 5_000)
    |> Map.put_new(:gateway_selection_failure_threshold, 2)
    |> Map.put_new(:empty_answer_ttl, 0)
    |> Map.put_new(:txt_answer_ttl, 5)
    |> Map.put_new(:ingress_window_ms, 10_000)
    |> Map.put_new(:ingress_source_request_limit, 64)
    |> Map.put_new(:ingress_source_malformed_limit, 8)
    |> Map.put_new(:ingress_source_dampening_ms, 30_000)
    |> Map.put_new(:ingress_source_entry_limit, 1_024)
    |> Map.put_new(:ingress_global_active_source_limit, 256)
    |> Map.put_new(:upload_sink, SaffronServer.Mesh.OwnerSink)
    |> Map.put_new(:gateway_id, "gw-a")
    |> Map.put_new(:gateway_key_id, "gw-01")
    |> Map.put_new(:issuer_key_id, "issuer-01")
    |> Map.put_new(:issuer_scope, "saffron-operator-a")
    |> Map.put_new(:version, 1)
    |> Map.put_new(:suite_id, 1)
    |> Map.put_new(:initial_epoch_ref, 1)
    |> Map.put_new(:recovery_allowed, true)
    |> Map.put(:gateway_seed, gateway_seed)
    |> Map.put(:gateway_seed_source_kind, gateway_seed_source_kind)
    |> Map.put(:issuer_seed, issuer_seed)
    |> Map.put(:issuer_seed_source_kind, issuer_seed_source_kind)
    |> Map.put(:issuer_public_key, issuer_public_key)
    |> Map.update!(:bind_ip, &normalize_ip!(&1, :gateway_bind_ip))
    |> Map.drop([
      :gateway_seed_hex,
      :issuer_seed_hex,
      :issuer_public_key_hex,
      :gateway_seed_source,
      :issuer_seed_source
    ])
  end

  defp normalize_mesh_opts!(values, posture) when posture in [:prototype, :production] do
    alias SaffronServer.Core.Crypto

    {identity_private_key, identity_private_key_source_kind} =
      secret_material!(
        values,
        :identity_private_key_source,
        :identity_private_key_hex,
        :mesh_identity_private_key_hex,
        posture,
        allow_hex_fallback?: posture == :prototype,
        default_hex: String.duplicate("21", 32),
        required?: posture == :production
      )

    values
    |> Map.put_new(:node_id_ref, 0x11)
    |> Map.put_new(:listen_ip, {127, 0, 0, 1})
    |> Map.put_new(:listen_port, 0)
    |> Map.put_new(:identity_key_id, "mesh-key-prototype-01")
    |> Map.put_new(:identity_generation, "mesh-genesis")
    |> Map.put_new(:topology_generation, "topology-genesis")
    |> Map.put_new(:allow_owner_exit_fallback, posture == :prototype)
    |> Map.put_new(:route_ttl_ms, 30_000)
    |> Map.put_new(:ack_timeout_ms, 500)
    |> Map.put_new(:retry_budget, 2)
    |> Map.put_new(:max_inflight_mesh_chunks, 64)
    |> Map.put_new(:max_mesh_payload_bytes, 512)
    |> Map.put_new(:duplicate_window_size, 256)
    |> Map.put_new(:forwarder_queue_limit, 64)
    |> Map.put_new(:peers, [])
    |> Map.put(:identity_private_key, identity_private_key)
    |> Map.put(:identity_private_key_source_kind, identity_private_key_source_kind)
    |> Map.put(:identity_public_key, Crypto.x25519_public_from_private(identity_private_key))
    |> Map.update!(:listen_ip, &normalize_ip!(&1, :mesh_listen_ip))
    |> Map.update!(:identity_key_id, &validate_short_string!(&1, :mesh_identity_key_id))
    |> Map.update!(:identity_generation, &validate_short_string!(&1, :mesh_identity_generation))
    |> Map.update!(:topology_generation, &validate_short_string!(&1, :mesh_topology_generation))
    |> Map.update!(:peers, &normalize_mesh_peers!/1)
    |> Map.drop([:identity_private_key_source, :identity_private_key_hex])
  end

  defp normalize_exit_opts!(values, posture) do
    values
    |> Map.put_new(:max_active_bindings, 128)
    |> Map.put_new(:max_active_tasks, 32)
    |> Map.put_new(:binding_ttl_ms, 15_000)
    |> Map.put_new(:max_request_bytes, 16_384)
    |> Map.put_new(:max_response_bytes, 65_536)
    |> Map.put_new(:max_header_count, 32)
    |> Map.put_new(:max_header_bytes, 8_192)
    |> Map.put_new(:connect_timeout_ms, 1_000)
    |> Map.put_new(:receive_timeout_ms, 5_000)
    |> Map.put_new(:pool_timeout_ms, 1_000)
    |> Map.put_new(:retry_enabled, false)
    |> Map.put_new(:follow_redirects, false)
    |> Map.put_new(
      :allowed_schemes,
      if(posture == :production, do: [:https], else: [:http, :https])
    )
    |> Map.put_new(:allowed_host_suffixes, [])
    |> Map.put_new(:allowed_ports, if(posture == :production, do: [443], else: []))
    |> Map.put_new(:allow_literal_ips, posture != :production)
    |> Map.put_new(:redirect_limit, 3)
    |> Map.put_new(
      :denied_cidrs,
      if(posture == :production, do: default_denied_cidrs(), else: [])
    )
    |> Map.put_new(:exit_failure_threshold, 3)
    |> Map.put_new(:exit_circuit_cooldown_ms, 10_000)
    |> Map.update!(:allowed_schemes, &normalize_allowed_schemes!/1)
    |> Map.update!(:allowed_host_suffixes, &normalize_allowed_suffixes!/1)
    |> Map.update!(:allowed_ports, &normalize_allowed_ports!/1)
    |> Map.update!(:redirect_limit, &normalize_positive_integer!(&1, :exit_redirect_limit))
    |> Map.update!(:denied_cidrs, &normalize_denied_cidrs!/1)
  end

  defp validate_role!(role) when role in [:owner, :forwarder, :exit, :owner_exit], do: role

  defp validate_role!(role) do
    raise ArgumentError,
          "invalid node role #{inspect(role)}; expected :owner, :forwarder, :exit, or :owner_exit"
  end

  defp validate_boolean!(value, _name) when is_boolean(value), do: value

  defp validate_boolean!(value, name) do
    raise ArgumentError, "#{name} must be a boolean, got: #{inspect(value)}"
  end

  defp validate_string!(value, _name) when is_binary(value) and value != "", do: value

  defp validate_string!(value, name) do
    raise ArgumentError, "#{name} must be a non-empty string, got: #{inspect(value)}"
  end

  defp validate_optional_string!(nil, _name), do: nil

  defp validate_optional_string!(value, name) when is_binary(value) do
    value = String.trim(value)

    if value == "" do
      raise ArgumentError, "#{name} must be nil or a non-empty string"
    else
      value
    end
  end

  defp validate_optional_string!(value, name) do
    raise ArgumentError, "#{name} must be nil or a string, got: #{inspect(value)}"
  end

  defp validate_short_string!(value, name) when is_binary(value) do
    value = String.trim(value)

    if value != "" and byte_size(value) <= 64 do
      value
    else
      raise ArgumentError, "#{name} must be a non-empty string with at most 64 bytes"
    end
  end

  defp validate_short_string!(value, name) do
    raise ArgumentError, "#{name} must be a non-empty string, got: #{inspect(value)}"
  end

  defp decode_hex32!(value, name) when is_binary(value) do
    with {:ok, decoded} <- Base.decode16(value, case: :mixed),
         true <- byte_size(decoded) == 32 do
      decoded
    else
      _ ->
        raise ArgumentError, "#{name} must be a 32-byte hex string"
    end
  end

  defp align_gateway_service!(%Service{} = gateway, %Bootstrap{} = bootstrap, %Node{} = node) do
    gateway_id = Map.fetch!(gateway.opts, :gateway_id)
    issuer_key_id = Map.fetch!(gateway.opts, :issuer_key_id)

    issuer_public_key =
      case Bootstrap.trusted_public_key(bootstrap, issuer_key_id) do
        {:ok, public_key} ->
          public_key

        {:error, :unknown_trusted_key} ->
          raise ArgumentError, "bootstrap does not trust gateway issuer key #{issuer_key_id}"
      end

    if Map.get(gateway.opts, :issuer_scope) != Bootstrap.issuer_scope(bootstrap) do
      raise ArgumentError, "gateway issuer_scope must match bootstrap_issuer_id"
    end

    unless Bootstrap.gateway_authorized?(bootstrap, gateway_id, node.service_id) do
      raise ArgumentError, "gateway #{gateway_id} is not authorized by bootstrap"
    end

    %Service{
      gateway
      | opts:
          gateway.opts
          |> Map.put(:issuer_public_key, issuer_public_key)
          |> Map.put(
            :recovery_allowed,
            gateway.opts.recovery_allowed and Bootstrap.session_recovery_allowed?(bootstrap)
          )
    }
  end

  defp bootstrap_trust_signers(values, %Service{} = gateway) do
    explicit =
      values
      |> Map.get(:trusted_signers, [])
      |> Enum.map(fn signer ->
        signer = Enum.into(signer, %{})

        %{
          signer_id: Map.fetch!(signer, :signer_id),
          algorithm_id: Map.get(signer, :algorithm_id, "ed25519"),
          key_id: Map.fetch!(signer, :key_id),
          public_key:
            signer
            |> Map.fetch!(:public_key_hex)
            |> decode_hex32!(:bootstrap_trusted_signer_public_key_hex)
        }
      end)

    case {explicit, Map.get(gateway.opts, :issuer_public_key)} do
      {[], issuer_public_key} when is_binary(issuer_public_key) ->
        [
          %{
            signer_id:
              Map.get(
                values,
                :trusted_signer_id,
                Map.get(values, :bootstrap_issuer_id, "saffron-operator-a")
              ),
            algorithm_id: "ed25519",
            key_id: Map.get(values, :trusted_key_id, "issuer-01"),
            public_key: issuer_public_key
          }
        ]

      _ ->
        explicit
    end
  end

  defp default_bootstrap_record(%Node{} = node, %Service{} = gateway, values) do
    issuer_id =
      Map.get(
        values,
        :bootstrap_issuer_id,
        Map.get(gateway.opts, :issuer_scope, "saffron-operator-a")
      )

    issuer_key_id =
      Map.get(values, :trusted_key_id, Map.get(gateway.opts, :issuer_key_id, "issuer-01"))

    %{
      "envelope" => %{
        "record_version" => 1,
        "record_id" => Map.get(values, :record_id, "bootstrap-local-default"),
        "issued_at" => Map.get(values, :issued_at, 1_735_689_600),
        "not_before" => Map.get(values, :not_before, 1_735_689_600),
        "not_after" => Map.get(values, :not_after, 1_893_456_000),
        "bootstrap_issuer_id" => issuer_id,
        "subject_id" => Map.get(values, :subject_id, "saffron-main")
      },
      "payload" => %{
        "service_id" => node.service_id,
        "trusted_keys" => [
          %{
            "key_id" => issuer_key_id,
            "algorithm_id" => "ed25519",
            "public_key_hex" =>
              Base.encode16(Map.fetch!(gateway.opts, :issuer_public_key), case: :lower)
          }
        ],
        "gateway_list" => [
          %{
            "gateway_id" => Map.fetch!(gateway.opts, :gateway_id),
            "service_id" => node.service_id,
            "path_family_set" => ["dns-ingress"],
            "priority_class" => 10,
            "validity_hint" => "current"
          }
        ],
        "profile_default" => Map.get(values, :profile_default, "P-STEADY"),
        "profile_allowlist" =>
          Map.get(values, :profile_allowlist, ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"]),
        "network_rules" => %{
          "carrier_allowlist" => Map.get(values, :carrier_allowlist, ["dns-encrypted"]),
          "session_recovery_allowed" => Map.get(values, :session_recovery_allowed, true),
          "max_attempts" => 1
        },
        "feature_flags" => %{
          "allow_session_recovery" => Map.get(values, :allow_session_recovery, true),
          "mesh_forwarding" => Map.get(values, :mesh_forwarding, true)
        }
      },
      "signatures" => [
        %{
          "signer_id" => issuer_id,
          "algorithm_id" => "ed25519",
          "key_id" => issuer_key_id
        }
      ]
    }
  end

  defp normalize_mesh_peers!(peers) when is_list(peers) do
    Enum.map(peers, fn peer ->
      peer =
        case peer do
          values when is_list(values) -> Enum.into(values, %{})
          values when is_map(values) -> values
          _ -> raise ArgumentError, "mesh peer must be a map or keyword list"
        end

      %{
        node_id_ref: Map.get(peer, :node_id_ref) || Map.fetch!(peer, "node_id_ref"),
        role: Map.get(peer, :role) || Map.fetch!(peer, "role"),
        host:
          normalize_ip!(
            Map.get(peer, :host) || Map.get(peer, "host") || {127, 0, 0, 1},
            :mesh_peer_host
          ),
        port: Map.get(peer, :port) || Map.fetch!(peer, "port"),
        admission:
          normalize_peer_admission!(
            Map.get(peer, :admission) || Map.get(peer, "admission") || :admitted
          ),
        topology_generation:
          validate_short_string!(
            Map.get(peer, :topology_generation) || Map.get(peer, "topology_generation") ||
              "topology-genesis",
            :mesh_peer_topology_generation
          ),
        accepted_identity_keys:
          normalize_peer_identity_keys!(
            Map.get(peer, :accepted_identity_keys) || Map.get(peer, "accepted_identity_keys") ||
              []
          )
      }
    end)
  end

  defp normalize_mesh_peers!(_value) do
    raise ArgumentError, "mesh peers must be a list"
  end

  defp normalize_peer_identity_keys!(keys) when is_list(keys) do
    if keys == [] do
      raise ArgumentError, "mesh peer accepted_identity_keys must not be empty"
    end

    if length(keys) > 2 do
      raise ArgumentError, "mesh peer accepted_identity_keys must contain at most two entries"
    end

    Enum.map(keys, fn key ->
      key =
        case key do
          values when is_list(values) -> Enum.into(values, %{})
          values when is_map(values) -> values
          _ -> raise ArgumentError, "mesh peer identity key must be a map or keyword list"
        end

      %SaffronServer.Mesh.PeerIdentityKey{
        key_id:
          validate_short_string!(
            Map.get(key, :key_id) || Map.fetch!(key, "key_id"),
            :mesh_peer_key_id
          ),
        generation:
          validate_short_string!(
            Map.get(key, :generation) || Map.fetch!(key, "generation"),
            :mesh_peer_key_generation
          ),
        public_key:
          (Map.get(key, :public_key_hex) || Map.fetch!(key, "public_key_hex"))
          |> decode_hex32!(:mesh_peer_public_key_hex)
      }
    end)
  end

  defp normalize_peer_identity_keys!(_value) do
    raise ArgumentError, "mesh peer accepted_identity_keys must be a list"
  end

  defp normalize_peer_admission!(:admitted), do: :admitted
  defp normalize_peer_admission!("admitted"), do: :admitted
  defp normalize_peer_admission!(:retired), do: :retired
  defp normalize_peer_admission!("retired"), do: :retired

  defp normalize_peer_admission!(value) do
    raise ArgumentError,
          "mesh peer admission must be :admitted or :retired, got: #{inspect(value)}"
  end

  defp normalize_allowed_schemes!(schemes) when is_list(schemes) do
    Enum.map(schemes, fn
      :http -> :http
      :https -> :https
      "http" -> :http
      "https" -> :https
      value -> raise ArgumentError, "unsupported exit scheme #{inspect(value)}"
    end)
  end

  defp normalize_allowed_schemes!(_value) do
    raise ArgumentError, "exit allowed_schemes must be a list"
  end

  defp normalize_allowed_suffixes!(suffixes) when is_list(suffixes) do
    Enum.map(suffixes, fn suffix ->
      suffix
      |> validate_string!(:exit_allowed_host_suffix)
      |> String.downcase()
      |> String.trim_leading(".")
    end)
  end

  defp normalize_allowed_suffixes!(_value) do
    raise ArgumentError, "exit allowed_host_suffixes must be a list"
  end

  defp normalize_allowed_ports!(ports) when is_list(ports) do
    Enum.map(ports, fn
      port when is_integer(port) and port > 0 and port <= 65_535 -> port
      value -> raise ArgumentError, "invalid exit allowed port #{inspect(value)}"
    end)
  end

  defp normalize_allowed_ports!(_value),
    do: raise(ArgumentError, "exit allowed_ports must be a list")

  defp normalize_denied_cidrs!(cidrs) when is_list(cidrs) do
    Enum.map(cidrs, fn
      {network, mask, family} when family in [:inet, :inet6] -> {network, mask, family}
      cidr when is_binary(cidr) -> parse_cidr!(cidr)
      value -> raise ArgumentError, "invalid exit denied CIDR #{inspect(value)}"
    end)
  end

  defp normalize_denied_cidrs!(_value),
    do: raise(ArgumentError, "exit denied_cidrs must be a list")

  defp validate_runtime_posture!(%Runtime{} = runtime) do
    validate_listener_posture!(runtime)
    validate_bootstrap_posture!(runtime)
    validate_operator_state_posture!(runtime)
    validate_secret_posture!(runtime)
    validate_cluster_posture!(runtime)
    validate_service_posture!(runtime)
    runtime
  end

  defp validate_listener_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_listener_posture!(%Runtime{posture: :production} = runtime) do
    gateway = runtime.gateway.opts
    mesh = runtime.mesh.opts

    cond do
      gateway.port in [nil, 0] ->
        raise ArgumentError, "production posture requires explicit gateway.port"

      mesh.listen_port in [nil, 0] ->
        raise ArgumentError, "production posture requires explicit mesh.listen_port"

      blank_string?(gateway.zone) ->
        raise ArgumentError, "production posture requires explicit gateway.zone"

      gateway.fronting_mode != :dns_fronted ->
        raise ArgumentError,
              "production posture requires gateway.fronting_mode to be :dns_fronted"

      gateway.fronting_public_udp_port in [nil, 0] ->
        raise ArgumentError,
              "production posture requires explicit gateway.fronting_public_udp_port"

      gateway.fronting_tcp_capable != true ->
        raise ArgumentError,
              "production posture requires gateway.fronting_tcp_capable to be true"

      loopback_ip?(gateway.bind_ip) ->
        raise ArgumentError, "production posture rejects loopback gateway.bind_ip"

      loopback_ip?(mesh.listen_ip) ->
        raise ArgumentError, "production posture rejects loopback mesh.listen_ip"

      Enum.any?(mesh.peers, &loopback_ip?(&1.host)) ->
        raise ArgumentError, "production posture rejects loopback mesh peer endpoints"

      true ->
        :ok
    end
  end

  defp validate_bootstrap_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_bootstrap_posture!(%Runtime{posture: :production} = runtime) do
    values =
      :saffron_server
      |> Application.get_env(:bootstrap, [])
      |> Enum.into(%{})

    cond do
      implicit_bootstrap_source?(values) ->
        raise ArgumentError, "production posture requires explicit bootstrap input"

      Map.get(values, :issuer_seed_hex) != nil ->
        raise ArgumentError,
              "production posture rejects bootstrap.issuer_seed_hex fallback signing material"

      Map.get(values, :candidates, []) != [] ->
        raise ArgumentError,
              "production posture does not support configured staged bootstrap candidates without durable operator state"

      Map.get(values, :revocations, []) != [] ->
        raise ArgumentError,
              "production posture does not support configured revocation inventory without durable operator state"

      runtime.bootstrap_state != :active ->
        raise ArgumentError, "production posture requires an active bootstrap"

      true ->
        :ok
    end
  end

  defp validate_operator_state_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_operator_state_posture!(%Runtime{posture: :production} = runtime) do
    cond do
      runtime.operator_state.enabled != true ->
        raise ArgumentError, "production posture requires operator_state.enabled"

      blank_string?(runtime.operator_state.dir) ->
        raise ArgumentError, "production posture requires operator_state.dir"

      runtime.metrics.snapshot_enabled != true ->
        raise ArgumentError, "production posture requires metrics.snapshot_enabled"

      blank_string?(runtime.metrics.snapshot_path) ->
        raise ArgumentError, "production posture requires metrics.snapshot_path"

      true ->
        :ok
    end
  end

  defp validate_secret_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_secret_posture!(%Runtime{posture: :production} = runtime) do
    gateway = runtime.gateway.opts
    mesh = runtime.mesh.opts

    cond do
      gateway.gateway_seed_source_kind not in [:env, :file] ->
        raise ArgumentError,
              "production posture requires gateway key material from env or file source"

      gateway.issuer_seed_source_kind not in [:env, :file, :public_key_only] ->
        raise ArgumentError,
              "production posture requires issuer trust material from env, file, or explicit public key"

      mesh.identity_private_key_source_kind not in [:env, :file] ->
        raise ArgumentError,
              "production posture requires mesh identity key material from env or file source"

      runtime.node.service_id == "main-network" ->
        raise ArgumentError, "production posture rejects default node.service_id"

      gateway.gateway_id == "gw-a" ->
        raise ArgumentError, "production posture rejects default gateway.gateway_id"

      gateway.gateway_key_id == "gw-01" ->
        raise ArgumentError, "production posture rejects default gateway.gateway_key_id"

      gateway.issuer_key_id == "issuer-01" ->
        raise ArgumentError, "production posture rejects default gateway.issuer_key_id"

      gateway.issuer_scope == "saffron-operator-a" ->
        raise ArgumentError, "production posture rejects default gateway.issuer_scope"

      gateway.zone == "saffron.test" ->
        raise ArgumentError, "production posture rejects default gateway.zone"

      true ->
        :ok
    end
  end

  defp validate_cluster_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_cluster_posture!(%Runtime{posture: :production, cluster: %Cluster{} = cluster}) do
    if cluster.enabled and cluster.topologies == [] do
      raise ArgumentError, "production posture rejects cluster.enabled with empty topologies"
    end
  end

  defp validate_service_posture!(%Runtime{posture: :prototype}), do: :ok

  defp validate_service_posture!(
         %Runtime{posture: :production, simulation: simulation, mesh: mesh} = runtime
       ) do
    admitted_peers = Enum.filter(mesh.opts.peers, &(&1.admission == :admitted))
    admitted_forwarders = Enum.filter(admitted_peers, &(&1.role == :forwarder))
    admitted_exits = Enum.filter(admitted_peers, &(&1.role == :exit))

    cond do
      simulation.enabled ->
        raise ArgumentError, "production posture does not allow simulation.enabled"

      runtime.node.role == :owner_exit ->
        raise ArgumentError, "production posture rejects node.role :owner_exit"

      runtime.mesh.opts.identity_key_id == "mesh-key-prototype-01" ->
        raise ArgumentError, "production posture rejects default mesh.identity_key_id"

      runtime.mesh.opts.identity_generation == "mesh-genesis" ->
        raise ArgumentError, "production posture rejects default mesh.identity_generation"

      runtime.mesh.opts.topology_generation == "topology-genesis" ->
        raise ArgumentError, "production posture rejects default mesh.topology_generation"

      Enum.any?(mesh.opts.peers, &(&1.topology_generation != mesh.opts.topology_generation)) ->
        raise ArgumentError,
              "production posture requires all mesh peers to match mesh.topology_generation"

      mesh.opts.allow_owner_exit_fallback ->
        raise ArgumentError,
              "production posture requires mesh.allow_owner_exit_fallback to be false"

      runtime.node.role == :owner and not runtime.gateway.enabled ->
        raise ArgumentError, "production posture requires node.role :owner to run gateway ingress"

      runtime.node.role == :owner and runtime.exit.enabled ->
        raise ArgumentError, "production posture rejects owner nodes with local exit enabled"

      runtime.node.role == :owner and admitted_exits == [] ->
        raise ArgumentError,
              "production posture requires owner nodes to enroll at least one admitted exit peer"

      runtime.node.role == :owner and admitted_forwarders == [] ->
        raise ArgumentError,
              "production posture requires owner nodes to enroll at least one admitted forwarder peer"

      runtime.node.role == :forwarder and runtime.gateway.enabled ->
        raise ArgumentError, "production posture rejects forwarder nodes running gateway ingress"

      runtime.node.role == :forwarder and runtime.exit.enabled ->
        raise ArgumentError, "production posture rejects forwarder nodes running exit egress"

      runtime.node.role == :exit and runtime.gateway.enabled ->
        raise ArgumentError, "production posture rejects exit nodes running gateway ingress"

      runtime.exit.enabled and runtime.exit.opts.allowed_host_suffixes == [] ->
        raise ArgumentError,
              "production posture requires exit.allowed_host_suffixes when exit.enabled is true"

      true ->
        :ok
    end
  end

  defp secret_material!(
         values,
         source_key,
         hex_key,
         error_name,
         posture,
         opts
       )
       when posture in [:prototype, :production] do
    source = Map.get(values, source_key)
    allow_hex_fallback? = Keyword.fetch!(opts, :allow_hex_fallback?)
    required? = Keyword.fetch!(opts, :required?)
    default_hex = Keyword.get(opts, :default_hex)
    configured_hex = Map.get(values, hex_key)

    cond do
      configured_hex != nil and allow_hex_fallback? ->
        {decode_hex32!(configured_hex, error_name), :config_hex}

      source != nil ->
        load_secret_from_source!(source, error_name)

      default_hex && allow_hex_fallback? ->
        {decode_hex32!(default_hex, error_name), :prototype_default}

      required? ->
        emit_secret_source_failure(error_name, :missing_source, posture)

        raise ArgumentError,
              "production posture requires #{source_key} sourced from env or file"

      true ->
        {nil, nil}
    end
  end

  defp load_secret_from_source!(source, name) do
    case normalize_secret_source(source) do
      {:env, env_var} ->
        case System.get_env(env_var) do
          nil ->
            emit_secret_source_failure(name, :missing_env_secret, :runtime)
            raise ArgumentError, "#{name} env source #{env_var} is not set"

          value ->
            secret = decode_hex32!(value, name)
            emit_secret_source_loaded(name, :env)
            {secret, :env}
        end

      {:file, path} ->
        validate_secret_file!(path, name)

        case File.read(path) do
          {:ok, value} ->
            secret =
              value
              |> String.trim()
              |> decode_hex32!(name)

            emit_secret_source_loaded(name, :file)
            {secret, :file}

          {:error, reason} ->
            emit_secret_source_failure(name, :file_read_failed, reason)
            raise ArgumentError, "#{name} file source #{path} could not be read"
        end
    end
  end

  defp normalize_secret_source({kind, value}) when kind in [:env, :file] and is_binary(value),
    do: {kind, value}

  defp normalize_secret_source(value) when is_binary(value) do
    case String.split(value, ":", parts: 2) do
      ["env", env_var] when env_var != "" -> {:env, env_var}
      ["file", path] when path != "" -> {:file, path}
      _ -> raise ArgumentError, "secret source must be env:NAME or file:/path"
    end
  end

  defp normalize_secret_source(_value) do
    raise ArgumentError, "secret source must be {:env, name}, {:file, path}, or env/file string"
  end

  defp validate_secret_file!(path, name) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} ->
        if match?({:unix, _}, :os.type()) and Bitwise.band(mode, 0o077) != 0 do
          emit_secret_source_failure(name, :weak_file_permissions, path)
          raise ArgumentError, "#{name} file source #{path} must not be group/world accessible"
        end

      {:ok, %File.Stat{}} ->
        emit_secret_source_failure(name, :invalid_file_type, path)
        raise ArgumentError, "#{name} file source #{path} must be a regular file"

      {:error, reason} ->
        emit_secret_source_failure(name, :file_stat_failed, reason)
        raise ArgumentError, "#{name} file source #{path} could not be stat'ed"
    end
  end

  defp normalize_positive_integer!(value, _name) when is_integer(value) and value > 0, do: value

  defp normalize_positive_integer!(value, name),
    do: raise(ArgumentError, "#{name} must be a positive integer, got: #{inspect(value)}")

  defp default_denied_cidrs do
    [
      "0.0.0.0/8",
      "10.0.0.0/8",
      "100.64.0.0/10",
      "127.0.0.0/8",
      "169.254.0.0/16",
      "172.16.0.0/12",
      "192.168.0.0/16",
      "224.0.0.0/4",
      "::1/128",
      "fc00::/7",
      "fe80::/10"
    ]
  end

  defp parse_cidr!(cidr) do
    case String.split(cidr, "/", parts: 2) do
      [address, prefix] ->
        with {prefix_length, ""} <- Integer.parse(prefix),
             {:ok, network} <- :inet.parse_address(String.to_charlist(address)) do
          cidr_tuple(network, prefix_length)
        else
          _ -> raise ArgumentError, "invalid CIDR #{cidr}"
        end

      _ ->
        raise ArgumentError, "invalid CIDR #{cidr}"
    end
  end

  defp cidr_tuple(address, prefix_length)
       when tuple_size(address) == 4 and prefix_length in 0..32 do
    mask =
      if prefix_length == 0 do
        0
      else
        Bitwise.bsl(0xFFFFFFFF, 32 - prefix_length) &&& 0xFFFFFFFF
      end

    {address, mask, :inet}
  end

  defp cidr_tuple(address, prefix_length)
       when tuple_size(address) == 8 and prefix_length in 0..128 do
    mask =
      if prefix_length == 0 do
        0
      else
        Bitwise.bsl((1 <<< 128) - 1, 128 - prefix_length) &&& (1 <<< 128) - 1
      end

    {address, mask, :inet6}
  end

  defp cidr_tuple(_address, _prefix_length) do
    raise ArgumentError, "invalid CIDR prefix length"
  end

  defp emit_secret_source_loaded(name, source_kind) do
    :telemetry.execute(
      [:saffron_server, :config, :secret_source_loaded],
      %{count: 1},
      %{name: name, source_kind: source_kind}
    )
  end

  defp emit_secret_source_failure(name, reason, detail) do
    :telemetry.execute(
      [:saffron_server, :config, :secret_source_failure],
      %{count: 1},
      %{name: name, reason: reason, detail: inspect(detail)}
    )
  end

  defp normalize_ip!(value, _name) when is_tuple(value), do: value

  defp normalize_ip!(value, name) when is_binary(value) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, ip} -> ip
      {:error, _reason} -> raise ArgumentError, "#{name} must be a valid IP address"
    end
  end

  defp normalize_ip!(value, name) do
    raise ArgumentError, "#{name} must be an IP tuple or string, got: #{inspect(value)}"
  end

  defp loopback_ip?({127, _, _, _}), do: true
  defp loopback_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback_ip?(_), do: false

  defp implicit_bootstrap_source?(values) do
    not (is_binary(Map.get(values, :uri)) or is_binary(Map.get(values, :path)) or
           is_binary(Map.get(values, :canonical_json)) or match?(%{}, Map.get(values, :record)))
  end

  defp blank_string?(value), do: not is_binary(value) or String.trim(value) == ""
end

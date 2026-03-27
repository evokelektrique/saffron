import Config

if config_env() in [:dev, :test, :prod] do
  parse_bool = fn
    nil -> nil
    value when value in ["1", "true", "TRUE", "yes", "YES"] -> true
    value when value in ["0", "false", "FALSE", "no", "NO"] -> false
    _ -> nil
  end

  parse_profile = fn
    nil -> nil
    "P-SCARCE" -> :p_scarce
    "P-STEADY" -> :p_steady
    "P-OPPORTUNISTIC" -> :p_opportunistic
    "p_scarce" -> :p_scarce
    "p_steady" -> :p_steady
    "p_opportunistic" -> :p_opportunistic
    _ -> nil
  end

  parse_role = fn
    nil -> nil
    "owner" -> :owner
    "forwarder" -> :forwarder
    "exit" -> :exit
    "owner_exit" -> :owner_exit
    _ -> nil
  end

  parse_posture = fn
    nil -> nil
    "prototype" -> :prototype
    "production" -> :production
    _ -> nil
  end

  parse_ip = fn
    nil ->
      nil

    value ->
      case :inet.parse_address(String.to_charlist(value)) do
        {:ok, ip} -> ip
        {:error, _reason} -> nil
      end
  end

  parse_int = fn
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {parsed, ""} -> parsed
        _ -> nil
      end
  end

  parse_json = fn
    nil ->
      nil

    value ->
      case Jason.decode(value) do
        {:ok, parsed} -> parsed
        {:error, _reason} -> nil
      end
  end

  maybe_merge = fn key, values ->
    if values == [] do
      :ok
    else
      config :saffron_server,
             key,
             Keyword.merge(Application.get_env(:saffron_server, key, []), values)
    end
  end

  maybe_put_top_level = fn key, value ->
    if value != nil do
      config :saffron_server, key, value
    end
  end

  maybe_put_top_level.(:posture, parse_posture.(System.get_env("SAFFRON_SERVER_POSTURE")))
  maybe_put_top_level.(:profile, parse_profile.(System.get_env("SAFFRON_SERVER_PROFILE")))

  node_values =
    []
    |> then(fn values ->
      case parse_role.(System.get_env("SAFFRON_SERVER_NODE_ROLE")) do
        nil -> values
        role -> Keyword.put(values, :role, role)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_NODE_NAME") do
        nil -> values
        name -> Keyword.put(values, :name, name)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_SERVICE_ID") do
        nil -> values
        service_id -> Keyword.put(values, :service_id, service_id)
      end
    end)

  maybe_merge.(:node, node_values)

  bootstrap_values =
    []
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_BOOTSTRAP_URI") do
        nil -> values
        uri -> Keyword.put(values, :uri, uri)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_BOOTSTRAP_PATH") do
        nil -> values
        path -> Keyword.put(values, :path, path)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_STRICT_BOOTSTRAP")) do
        nil -> values
        strict_bootstrap -> Keyword.put(values, :strict_bootstrap, strict_bootstrap)
      end
    end)

  maybe_merge.(:bootstrap, bootstrap_values)

  cluster_values =
    []
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_CLUSTER_ENABLED")) do
        nil -> values
        cluster_enabled -> Keyword.put(values, :enabled, cluster_enabled)
      end
    end)
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_CLUSTER_TOPOLOGIES_JSON")) do
        nil -> values
        topologies -> Keyword.put(values, :topologies, topologies)
      end
    end)

  maybe_merge.(:cluster, cluster_values)

  operator_state_values =
    []
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_OPERATOR_STATE_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_OPERATOR_STATE_DIR") do
        nil -> values
        dir -> Keyword.put(values, :dir, dir)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_OPERATOR_STATE_SNAPSHOT_FILE") do
        nil -> values
        snapshot_file -> Keyword.put(values, :snapshot_file, snapshot_file)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_OPERATOR_STATE_EVENTS_FILE") do
        nil -> values
        events_file -> Keyword.put(values, :events_file, events_file)
      end
    end)
    |> then(fn values ->
      case parse_int.(System.get_env("SAFFRON_SERVER_OPERATOR_STATE_MAX_EVENTS")) do
        nil -> values
        max_events -> Keyword.put(values, :max_events, max_events)
      end
    end)

  maybe_merge.(:operator_state, operator_state_values)

  metrics_values =
    []
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_METRICS_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_METRICS_SNAPSHOT_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :snapshot_enabled, enabled)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_METRICS_SNAPSHOT_PATH") do
        nil -> values
        snapshot_path -> Keyword.put(values, :snapshot_path, snapshot_path)
      end
    end)
    |> then(fn values ->
      case parse_int.(System.get_env("SAFFRON_SERVER_METRICS_SNAPSHOT_INTERVAL_MS")) do
        nil -> values
        snapshot_interval_ms -> Keyword.put(values, :snapshot_interval_ms, snapshot_interval_ms)
      end
    end)

  maybe_merge.(:metrics, metrics_values)

  gateway_values =
    []
    |> then(fn values ->
      case parse_ip.(System.get_env("SAFFRON_SERVER_GATEWAY_BIND_IP")) do
        nil -> values
        ip -> Keyword.put(values, :bind_ip, ip)
      end
    end)
    |> then(fn values ->
      case parse_int.(System.get_env("SAFFRON_SERVER_GATEWAY_PORT")) do
        nil -> values
        port -> Keyword.put(values, :port, port)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_GATEWAY_ZONE") do
        nil -> values
        zone -> Keyword.put(values, :zone, zone)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_GATEWAY_ID") do
        nil -> values
        gateway_id -> Keyword.put(values, :gateway_id, gateway_id)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_GATEWAY_KEY_ID") do
        nil -> values
        gateway_key_id -> Keyword.put(values, :gateway_key_id, gateway_key_id)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_ISSUER_SCOPE") do
        nil -> values
        issuer_scope -> Keyword.put(values, :issuer_scope, issuer_scope)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_ISSUER_KEY_ID") do
        nil -> values
        issuer_key_id -> Keyword.put(values, :issuer_key_id, issuer_key_id)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_ISSUER_PUBLIC_KEY_HEX") do
        nil ->
          values

        issuer_public_key_hex ->
          Keyword.put(values, :issuer_public_key_hex, issuer_public_key_hex)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_GATEWAY_FRONTING_MODE") do
        nil -> values
        "dns_fronted" -> Keyword.put(values, :fronting_mode, :dns_fronted)
        "direct_udp" -> Keyword.put(values, :fronting_mode, :direct_udp)
        _ -> values
      end
    end)
    |> then(fn values ->
      case parse_int.(System.get_env("SAFFRON_SERVER_GATEWAY_FRONTING_PUBLIC_UDP_PORT")) do
        nil -> values
        public_port -> Keyword.put(values, :fronting_public_udp_port, public_port)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_GATEWAY_FRONTING_TCP_CAPABLE")) do
        nil -> values
        tcp_capable -> Keyword.put(values, :fronting_tcp_capable, tcp_capable)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_GATEWAY_SEED_SOURCE") do
        nil -> values
        source -> Keyword.put(values, :gateway_seed_source, source)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_ISSUER_SEED_SOURCE") do
        nil -> values
        source -> Keyword.put(values, :issuer_seed_source, source)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_GATEWAY_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)

  maybe_merge.(:gateway, gateway_values)

  mesh_values =
    []
    |> then(fn values ->
      case parse_ip.(System.get_env("SAFFRON_SERVER_MESH_LISTEN_IP")) do
        nil -> values
        ip -> Keyword.put(values, :listen_ip, ip)
      end
    end)
    |> then(fn values ->
      case parse_int.(System.get_env("SAFFRON_SERVER_MESH_LISTEN_PORT")) do
        nil -> values
        port -> Keyword.put(values, :listen_port, port)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_MESH_IDENTITY_KEY_SOURCE") do
        nil -> values
        source -> Keyword.put(values, :identity_private_key_source, source)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_MESH_IDENTITY_KEY_ID") do
        nil -> values
        key_id -> Keyword.put(values, :identity_key_id, key_id)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_MESH_IDENTITY_GENERATION") do
        nil -> values
        generation -> Keyword.put(values, :identity_generation, generation)
      end
    end)
    |> then(fn values ->
      case System.get_env("SAFFRON_SERVER_MESH_TOPOLOGY_GENERATION") do
        nil -> values
        generation -> Keyword.put(values, :topology_generation, generation)
      end
    end)
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_MESH_PEERS_JSON")) do
        nil -> values
        peers -> Keyword.put(values, :peers, peers)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_MESH_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)

  maybe_merge.(:mesh, mesh_values)

  exit_values =
    []
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON")) do
        nil ->
          values

        allowed_host_suffixes ->
          Keyword.put(values, :allowed_host_suffixes, allowed_host_suffixes)
      end
    end)
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON")) do
        nil -> values
        allowed_ports -> Keyword.put(values, :allowed_ports, allowed_ports)
      end
    end)
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_EXIT_ALLOWED_SCHEMES_JSON")) do
        nil -> values
        allowed_schemes -> Keyword.put(values, :allowed_schemes, allowed_schemes)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_EXIT_ALLOW_LITERAL_IPS")) do
        nil -> values
        allow_literal_ips -> Keyword.put(values, :allow_literal_ips, allow_literal_ips)
      end
    end)
    |> then(fn values ->
      case parse_json.(System.get_env("SAFFRON_SERVER_EXIT_DENIED_CIDRS_JSON")) do
        nil -> values
        denied_cidrs -> Keyword.put(values, :denied_cidrs, denied_cidrs)
      end
    end)
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_EXIT_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)

  maybe_merge.(:exit, exit_values)

  simulation_values =
    []
    |> then(fn values ->
      case parse_bool.(System.get_env("SAFFRON_SERVER_SIMULATION_ENABLED")) do
        nil -> values
        enabled -> Keyword.put(values, :enabled, enabled)
      end
    end)

  maybe_merge.(:simulation, simulation_values)
end

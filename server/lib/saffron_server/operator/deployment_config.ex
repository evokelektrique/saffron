defmodule SaffronServer.Operator.DeploymentConfig do
  @moduledoc """
  Operator-facing YAML deployment configuration loader.

  This format stays additive to the native `.exs` runtime config. It exists to
  drive release-host tooling such as secret generation, bootstrap rendering, env
  rendering, and fronting validation.
  """

  alias SaffronServer.Core.Crypto

  @type t :: %{
          version: pos_integer(),
          service: map(),
          bootstrap: map(),
          gateway: map(),
          mesh: map(),
          roles: %{required(atom()) => map()}
        }

  @spec load!(String.t()) :: t()
  def load!(path) when is_binary(path) do
    path
    |> YamlElixir.read_from_file!()
    |> normalize()
  end

  @spec normalize(map()) :: t()
  def normalize(%{} = raw) do
    %{
      version: require_integer(raw, "version"),
      service: normalize_service(fetch_map(raw, "service")),
      bootstrap: normalize_bootstrap(fetch_map(raw, "bootstrap")),
      gateway: normalize_gateway(fetch_map(raw, "gateway")),
      mesh: normalize_mesh(fetch_map(raw, "mesh")),
      roles: normalize_roles(fetch_map(raw, "roles"))
    }
    |> validate_roles!()
  end

  @spec role_names(t()) :: [atom()]
  def role_names(%{roles: roles}) do
    roles |> Map.keys() |> Enum.sort()
  end

  @spec role_config!(t(), atom() | String.t()) :: map()
  def role_config!(%{roles: roles}, role) do
    role = normalize_role(role)
    Map.fetch!(roles, role)
  end

  @spec bootstrap_output_path(t()) :: String.t()
  def bootstrap_output_path(%{service: service}) do
    Map.fetch!(service, :bootstrap_path)
  end

  @spec bootstrap_source_values(t(), keyword()) :: map()
  def bootstrap_source_values(config, opts \\ []) do
    service = config.service
    bootstrap = config.bootstrap
    gateway = config.gateway

    issuer_public_key_hex =
      Keyword.get(opts, :issuer_public_key_hex) || bootstrap.issuer_public_key_hex ||
        raise ArgumentError,
              "deployment config bootstrap.issuer_public_key_hex is required unless derived from issuer seed"

    %{
      "envelope" => %{
        "record_version" => 1,
        "record_id" => bootstrap.record_id,
        "issued_at" => bootstrap.issued_at,
        "not_before" => bootstrap.not_before,
        "not_after" => bootstrap.not_after,
        "bootstrap_issuer_id" => bootstrap.issuer_id,
        "subject_id" => bootstrap.subject_id
      },
      "payload" => %{
        "service_id" => service.service_id,
        "trusted_keys" => [
          %{
            "key_id" => bootstrap.issuer_key_id,
            "algorithm_id" => "ed25519",
            "public_key_hex" => issuer_public_key_hex
          }
        ],
        "gateway_list" => [
          %{
            "gateway_id" => gateway.gateway_id,
            "service_id" => service.service_id,
            "path_family_set" => ["dns-ingress"],
            "priority_class" => 10,
            "validity_hint" => "current"
          }
        ],
        "profile_default" => bootstrap.profile_default,
        "profile_allowlist" => bootstrap.profile_allowlist,
        "network_rules" => %{
          "carrier_allowlist" => bootstrap.carrier_allowlist,
          "session_recovery_allowed" => bootstrap.session_recovery_allowed,
          "max_attempts" => 1
        },
        "feature_flags" => %{
          "allow_session_recovery" => bootstrap.allow_session_recovery,
          "mesh_forwarding" => bootstrap.mesh_forwarding
        }
      },
      "signatures" => [
        %{
          "signer_id" => bootstrap.issuer_id,
          "algorithm_id" => "ed25519",
          "key_id" => bootstrap.issuer_key_id
        }
      ]
    }
  end

  @spec render_env(t(), atom() | String.t(), String.t()) :: %{required(String.t()) => String.t()}
  def render_env(%{} = config, role, secrets_dir) when is_binary(secrets_dir) do
    role = normalize_role(role)
    role_config = role_config!(config, role)
    secrets_dir = Path.expand(secrets_dir)
    mesh = config.mesh
    bootstrap = config.bootstrap
    gateway = config.gateway
    service = config.service

    peers =
      config.roles
      |> Enum.reject(fn {peer_role, _peer} -> peer_role == role end)
      |> Enum.map(fn {peer_role, peer_config} ->
        %{
          "node_id_ref" => peer_config.node_id_ref,
          "role" => Atom.to_string(peer_role),
          "host" => ip_to_string(peer_config.listen_ip),
          "port" => peer_config.listen_port,
          "admission" => "admitted",
          "topology_generation" => mesh.topology_generation,
          "accepted_identity_keys" => [
            %{
              "key_id" => peer_config.identity_key_id,
              "generation" => mesh.identity_generation,
              "public_key_hex" => peer_public_key_hex(secrets_dir, peer_role)
            }
          ]
        }
      end)

    base = %{
      "SAFFRON_SERVER_POSTURE" => "production",
      "SAFFRON_SERVER_NODE_ROLE" => Atom.to_string(role),
      "SAFFRON_SERVER_NODE_NAME" => role_config.node_name,
      "SAFFRON_SERVER_SERVICE_ID" => service.service_id,
      "SAFFRON_SERVER_BOOTSTRAP_PATH" => service.bootstrap_path,
      "SAFFRON_SERVER_STRICT_BOOTSTRAP" => "true",
      "SAFFRON_SERVER_CLUSTER_ENABLED" => "false",
      "SAFFRON_SERVER_OPERATOR_STATE_ENABLED" => "true",
      "SAFFRON_SERVER_OPERATOR_STATE_DIR" => service.operator_state_dir,
      "SAFFRON_SERVER_METRICS_ENABLED" => "true",
      "SAFFRON_SERVER_METRICS_SNAPSHOT_ENABLED" => "true",
      "SAFFRON_SERVER_METRICS_SNAPSHOT_PATH" => service.metrics_snapshot_path,
      "SAFFRON_SERVER_GATEWAY_ENABLED" => to_string(role == :owner),
      "SAFFRON_SERVER_GATEWAY_BIND_IP" => ip_to_string(gateway.bind_ip),
      "SAFFRON_SERVER_GATEWAY_PORT" => Integer.to_string(gateway.port),
      "SAFFRON_SERVER_GATEWAY_ZONE" => gateway.zone,
      "SAFFRON_SERVER_GATEWAY_ID" => gateway.gateway_id,
      "SAFFRON_SERVER_GATEWAY_KEY_ID" => gateway.gateway_key_id,
      "SAFFRON_SERVER_GATEWAY_FRONTING_MODE" => Atom.to_string(gateway.fronting_mode),
      "SAFFRON_SERVER_GATEWAY_FRONTING_PUBLIC_UDP_PORT" =>
        Integer.to_string(gateway.fronting_public_udp_port),
      "SAFFRON_SERVER_GATEWAY_FRONTING_TCP_CAPABLE" => to_string(gateway.fronting_tcp_capable),
      "SAFFRON_SERVER_GATEWAY_SEED_SOURCE" =>
        "file:#{Path.join(secrets_dir, "gateway_seed.hex")}",
      "SAFFRON_SERVER_ISSUER_SCOPE" => bootstrap.issuer_id,
      "SAFFRON_SERVER_ISSUER_KEY_ID" => bootstrap.issuer_key_id,
      "SAFFRON_SERVER_ISSUER_PUBLIC_KEY_HEX" =>
        bootstrap.issuer_public_key_hex || issuer_public_key_hex(secrets_dir),
      "SAFFRON_SERVER_MESH_ENABLED" => "true",
      "SAFFRON_SERVER_MESH_LISTEN_IP" => ip_to_string(role_config.listen_ip),
      "SAFFRON_SERVER_MESH_LISTEN_PORT" => Integer.to_string(role_config.listen_port),
      "SAFFRON_SERVER_MESH_IDENTITY_KEY_SOURCE" =>
        "file:#{Path.join(secrets_dir, "#{role}_mesh_identity.hex")}",
      "SAFFRON_SERVER_MESH_IDENTITY_KEY_ID" => role_config.identity_key_id,
      "SAFFRON_SERVER_MESH_IDENTITY_GENERATION" => mesh.identity_generation,
      "SAFFRON_SERVER_MESH_TOPOLOGY_GENERATION" => mesh.topology_generation,
      "SAFFRON_SERVER_MESH_PEERS_JSON" => Jason.encode!(peers),
      "SAFFRON_SERVER_EXIT_ENABLED" => to_string(role == :exit),
      "SAFFRON_SERVER_SIMULATION_ENABLED" => "false"
    }

    case role do
      :exit ->
        Map.merge(base, %{
          "SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON" =>
            Jason.encode!(role_config.exit_policy.allowed_host_suffixes),
          "SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON" =>
            Jason.encode!(role_config.exit_policy.allowed_ports),
          "SAFFRON_SERVER_EXIT_ALLOWED_SCHEMES_JSON" =>
            Jason.encode!(Enum.map(role_config.exit_policy.allowed_schemes, &Atom.to_string/1)),
          "SAFFRON_SERVER_EXIT_ALLOW_LITERAL_IPS" =>
            to_string(role_config.exit_policy.allow_literal_ips),
          "SAFFRON_SERVER_EXIT_DENIED_CIDRS_JSON" =>
            Jason.encode!(role_config.exit_policy.denied_cidrs)
        })

      _ ->
        base
    end
  end

  @spec render_runtime_json(t(), atom() | String.t(), String.t()) :: map()
  def render_runtime_json(config, role, secrets_dir) do
    env = render_env(config, role, secrets_dir)

    %{
      posture: env["SAFFRON_SERVER_POSTURE"],
      node: %{
        role: env["SAFFRON_SERVER_NODE_ROLE"],
        name: env["SAFFRON_SERVER_NODE_NAME"],
        service_id: env["SAFFRON_SERVER_SERVICE_ID"]
      },
      bootstrap: %{
        path: env["SAFFRON_SERVER_BOOTSTRAP_PATH"],
        strict_bootstrap: env["SAFFRON_SERVER_STRICT_BOOTSTRAP"]
      },
      gateway: %{
        enabled: env["SAFFRON_SERVER_GATEWAY_ENABLED"],
        zone: env["SAFFRON_SERVER_GATEWAY_ZONE"],
        fronting_mode: env["SAFFRON_SERVER_GATEWAY_FRONTING_MODE"]
      },
      mesh: %{
        listen_ip: env["SAFFRON_SERVER_MESH_LISTEN_IP"],
        listen_port: env["SAFFRON_SERVER_MESH_LISTEN_PORT"],
        peers: Jason.decode!(env["SAFFRON_SERVER_MESH_PEERS_JSON"])
      },
      exit: %{
        enabled: env["SAFFRON_SERVER_EXIT_ENABLED"],
        allowed_host_suffixes:
          decode_json_or_nil(env["SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON"]),
        allowed_ports: decode_json_or_nil(env["SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON"]),
        allowed_schemes: decode_json_or_nil(env["SAFFRON_SERVER_EXIT_ALLOWED_SCHEMES_JSON"])
      }
    }
  end

  @spec render_summary(t()) :: map()
  def render_summary(config) do
    %{
      service_id: config.service.service_id,
      bootstrap_record_id: config.bootstrap.record_id,
      bootstrap_output_path: config.service.bootstrap_path,
      gateway: %{
        gateway_id: config.gateway.gateway_id,
        zone: config.gateway.zone,
        bind_ip: ip_to_string(config.gateway.bind_ip),
        port: config.gateway.port
      },
      roles:
        for {role, values} <- config.roles, into: %{} do
          {role,
           %{
             node_name: values.node_name,
             listen_ip: ip_to_string(values.listen_ip),
             listen_port: values.listen_port
           }}
        end
    }
  end

  @spec secret_summary(t(), String.t()) :: map()
  def secret_summary(config, secrets_dir) do
    secrets_dir = Path.expand(secrets_dir)

    %{
      issuer_public_key_hex: issuer_public_key_hex(secrets_dir),
      gateway_seed_path: Path.join(secrets_dir, "gateway_seed.hex"),
      issuer_seed_path: Path.join(secrets_dir, "issuer_seed.hex"),
      mesh_public_keys:
        for role <- role_names(config), into: %{} do
          {role, peer_public_key_hex(secrets_dir, role)}
        end
    }
  end

  @spec fronting_contract(t()) :: map()
  def fronting_contract(config) do
    %{
      ingress_adapter: "SaffronServer.Gateway.DnsAdapter",
      zone: config.gateway.zone,
      bind_ip: ip_to_string(config.gateway.bind_ip),
      bind_port: config.gateway.port,
      fronting_mode: Atom.to_string(config.gateway.fronting_mode),
      fronting_public_udp_port: config.gateway.fronting_public_udp_port,
      fronting_tcp_capable: config.gateway.fronting_tcp_capable
    }
  end

  defp normalize_service(raw) do
    %{
      service_id: require_string(raw, "service_id"),
      bootstrap_path: Map.get(raw, "bootstrap_path", "/etc/saffron/bootstrap.json"),
      operator_state_dir: Map.get(raw, "operator_state_dir", "/var/lib/saffron/operator_state"),
      metrics_snapshot_path:
        Map.get(
          raw,
          "metrics_snapshot_path",
          "/var/lib/saffron/operator_state/metrics_snapshot.json"
        )
    }
  end

  defp normalize_bootstrap(raw) do
    %{
      issuer_id: require_string(raw, "issuer_id"),
      issuer_key_id: require_string(raw, "issuer_key_id"),
      subject_id: require_string(raw, "subject_id"),
      record_id: require_string(raw, "record_id"),
      issued_at: require_integer(raw, "issued_at"),
      not_before: require_integer(raw, "not_before"),
      not_after: require_integer(raw, "not_after"),
      profile_default: Map.get(raw, "profile_default", "P-STEADY"),
      profile_allowlist:
        string_list(
          Map.get(raw, "profile_allowlist", ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"])
        ),
      carrier_allowlist: string_list(Map.get(raw, "carrier_allowlist", ["dns-encrypted"])),
      session_recovery_allowed: Map.get(raw, "session_recovery_allowed", true),
      allow_session_recovery: Map.get(raw, "allow_session_recovery", true),
      mesh_forwarding: Map.get(raw, "mesh_forwarding", true),
      issuer_public_key_hex: optional_hex_string(raw, "issuer_public_key_hex")
    }
  end

  defp normalize_gateway(raw) do
    %{
      gateway_id: require_string(raw, "gateway_id"),
      gateway_key_id: require_string(raw, "gateway_key_id"),
      zone: require_string(raw, "zone"),
      bind_ip: normalize_ip(raw, "bind_ip"),
      port: require_integer(raw, "port"),
      fronting_mode: normalize_fronting_mode(Map.get(raw, "fronting_mode", "dns_fronted")),
      fronting_public_udp_port: require_integer(raw, "fronting_public_udp_port"),
      fronting_tcp_capable: Map.get(raw, "fronting_tcp_capable", true)
    }
  end

  defp normalize_mesh(raw) do
    %{
      topology_generation: require_string(raw, "topology_generation"),
      identity_generation: require_string(raw, "identity_generation")
    }
  end

  defp normalize_roles(raw) when map_size(raw) > 0 do
    raw
    |> Enum.map(fn {role_name, role_raw} ->
      role = normalize_role(role_name)

      values = %{
        node_name: require_string(role_raw, "node_name"),
        node_id_ref: require_integer(role_raw, "node_id_ref"),
        listen_ip: normalize_ip(role_raw, "listen_ip"),
        listen_port: require_integer(role_raw, "listen_port"),
        identity_key_id: require_string(role_raw, "identity_key_id"),
        exit_policy: normalize_exit_policy(role, Map.get(role_raw, "exit_policy", %{}))
      }

      {role, values}
    end)
    |> Map.new()
  end

  defp normalize_roles(_raw), do: raise(ArgumentError, "roles must be a non-empty map")

  defp normalize_exit_policy(:exit, raw) do
    %{
      allowed_host_suffixes: string_list(Map.get(raw, "allowed_host_suffixes", [])),
      allowed_ports: integer_list(Map.get(raw, "allowed_ports", [443])),
      allowed_schemes: enum_list(Map.get(raw, "allowed_schemes", ["https"]), [:http, :https]),
      allow_literal_ips: Map.get(raw, "allow_literal_ips", false),
      denied_cidrs: Map.get(raw, "denied_cidrs", [])
    }
    |> then(fn policy ->
      if policy.allowed_host_suffixes == [] do
        raise ArgumentError, "exit role requires exit_policy.allowed_host_suffixes"
      else
        policy
      end
    end)
  end

  defp normalize_exit_policy(_role, _raw), do: nil

  defp validate_roles!(%{roles: roles} = config) do
    for required <- [:owner, :forwarder, :exit] do
      unless Map.has_key?(roles, required) do
        raise ArgumentError, "deployment config requires role #{required}"
      end
    end

    config
  end

  defp fetch_map(raw, key) do
    case Map.get(raw, key) do
      value when is_map(value) -> value
      _ -> raise ArgumentError, "deployment config #{key} must be a map"
    end
  end

  defp require_string(raw, key) do
    case Map.get(raw, key) do
      value when is_binary(value) and value != "" -> value
      _ -> raise ArgumentError, "deployment config #{key} must be a non-empty string"
    end
  end

  defp require_integer(raw, key) do
    case Map.get(raw, key) do
      value when is_integer(value) and value > 0 -> value
      _ -> raise ArgumentError, "deployment config #{key} must be a positive integer"
    end
  end

  defp optional_hex_string(raw, key) do
    case Map.get(raw, key) do
      nil -> nil
      value when is_binary(value) and value != "" -> value
      _ -> raise ArgumentError, "deployment config #{key} must be a non-empty hex string"
    end
  end

  defp normalize_ip(raw, key) do
    case Map.get(raw, key) do
      value when is_binary(value) ->
        parse_ip!(value, key)

      values when is_list(values) ->
        values
        |> Enum.map(fn
          value when is_integer(value) and value >= 0 and value <= 255 -> value
          _ -> raise ArgumentError, "deployment config #{key} must contain octets"
        end)
        |> List.to_tuple()

      value when is_tuple(value) ->
        value

      _ ->
        raise ArgumentError, "deployment config #{key} must be an IP string or list"
    end
  end

  defp parse_ip!(value, key) do
    case :inet.parse_address(String.to_charlist(value)) do
      {:ok, ip} -> ip
      _ -> raise ArgumentError, "deployment config #{key} must be a valid IP address"
    end
  end

  defp string_list(values) when is_list(values) do
    Enum.map(values, fn
      value when is_binary(value) and value != "" -> value
      _ -> raise ArgumentError, "deployment config string list contains invalid value"
    end)
  end

  defp string_list(_value), do: raise(ArgumentError, "deployment config field must be a list")

  defp integer_list(values) when is_list(values) do
    Enum.map(values, fn
      value when is_integer(value) and value > 0 -> value
      _ -> raise ArgumentError, "deployment config integer list contains invalid value"
    end)
  end

  defp integer_list(_value), do: raise(ArgumentError, "deployment config field must be a list")

  defp enum_list(values, allowed) when is_list(values) do
    Enum.map(values, fn
      value when is_binary(value) ->
        atom = String.to_existing_atom(value)

        if atom in allowed do
          atom
        else
          raise ArgumentError, "deployment config enum list contains unsupported value"
        end

      value when is_atom(value) ->
        if value in allowed do
          value
        else
          raise ArgumentError, "deployment config enum list contains unsupported value"
        end

      _ ->
        raise ArgumentError, "deployment config enum list contains invalid value"
    end)
  rescue
    ArgumentError -> raise ArgumentError, "deployment config enum list contains unsupported value"
  end

  defp enum_list(_value, _allowed),
    do: raise(ArgumentError, "deployment config field must be a list")

  defp normalize_fronting_mode("dns_fronted"), do: :dns_fronted
  defp normalize_fronting_mode(:dns_fronted), do: :dns_fronted
  defp normalize_fronting_mode("direct_udp"), do: :direct_udp
  defp normalize_fronting_mode(:direct_udp), do: :direct_udp
  defp normalize_fronting_mode(_value), do: raise(ArgumentError, "unsupported fronting_mode")

  defp normalize_role(role) when role in [:owner, :forwarder, :exit], do: role

  defp normalize_role(role) when is_binary(role) do
    case role do
      "owner" -> :owner
      "forwarder" -> :forwarder
      "exit" -> :exit
      _ -> raise ArgumentError, "unsupported role #{inspect(role)}"
    end
  end

  defp normalize_role(other), do: raise(ArgumentError, "unsupported role #{inspect(other)}")

  defp issuer_public_key_hex(secrets_dir) do
    secrets_dir
    |> Path.join("issuer_seed.hex")
    |> File.read!()
    |> String.trim()
    |> Base.decode16!(case: :mixed)
    |> Crypto.ed25519_public_from_seed()
    |> Base.encode16(case: :lower)
  end

  defp peer_public_key_hex(secrets_dir, role) do
    secrets_dir
    |> Path.join("#{role}_mesh_identity.hex")
    |> File.read!()
    |> String.trim()
    |> Base.decode16!(case: :mixed)
    |> Crypto.x25519_public_from_private()
    |> Base.encode16(case: :lower)
  end

  defp ip_to_string(ip) when is_tuple(ip) do
    ip |> :inet.ntoa() |> to_string()
  end

  defp decode_json_or_nil(nil), do: nil
  defp decode_json_or_nil(value), do: Jason.decode!(value)
end

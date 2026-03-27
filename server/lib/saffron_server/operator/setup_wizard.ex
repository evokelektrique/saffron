defmodule SaffronServer.Operator.SetupWizard do
  @moduledoc false

  alias SaffronServer.Bootstrap
  alias SaffronServer.Operator.{BootstrapOps, DeploymentConfig, SecretOps}

  @docker_profile_defaults %{
    owner_bind_ip: "0.0.0.0",
    owner_mesh_ip: "172.31.0.11",
    forwarder_mesh_ip: "172.31.0.22",
    exit_mesh_ip: "172.31.0.33"
  }

  @host_profile_defaults %{
    owner_bind_ip: "0.0.0.0",
    owner_mesh_ip: "10.0.0.11",
    forwarder_mesh_ip: "10.0.0.22",
    exit_mesh_ip: "10.0.0.33"
  }

  @spec run!(String.t(), keyword()) :: map()
  def run!(out_dir, opts \\ []) when is_binary(out_dir) do
    out_dir = Path.expand(out_dir)
    prompt = Keyword.get(opts, :prompt, &default_prompt/3)
    force? = Keyword.get(opts, :force, false)
    now_unix = Keyword.get(opts, :now_unix, System.system_time(:second))
    suffix = Integer.to_string(now_unix)
    bootstrap_uri = Keyword.get(opts, :bootstrap_uri)
    profile = Keyword.get(opts, :profile, :host) |> normalize_profile!()
    imported_bootstrap = bootstrap_uri && bootstrap_defaults_from_uri!(bootstrap_uri)

    profile_defaults =
      case profile do
        :docker -> @docker_profile_defaults
        :host -> @host_profile_defaults
      end

    service_id =
      case imported_bootstrap do
        nil ->
          prompt_value(prompt, :service_id, "Service id", "svc-#{suffix}")

        imported ->
          imported.service_id
      end

    gateway_zone =
      prompt_value(prompt, :gateway_zone, "Gateway DNS zone", "saffron.example.test")

    fronting_public_udp_port =
      prompt_value(prompt, :fronting_public_udp_port, "Public UDP port", "53")
      |> parse_positive_integer!("fronting public UDP port")

    owner_bind_ip =
      prompt_value(
        prompt,
        :owner_bind_ip,
        "Owner gateway bind IP",
        profile_defaults.owner_bind_ip
      )

    owner_mesh_ip =
      prompt_value(prompt, :owner_mesh_ip, "Owner mesh IP", profile_defaults.owner_mesh_ip)

    forwarder_mesh_ip =
      prompt_value(
        prompt,
        :forwarder_mesh_ip,
        "Forwarder mesh IP",
        profile_defaults.forwarder_mesh_ip
      )

    exit_mesh_ip =
      prompt_value(prompt, :exit_mesh_ip, "Exit mesh IP", profile_defaults.exit_mesh_ip)

    exit_allowed_host_suffixes =
      prompt_value(
        prompt,
        :exit_allowed_host_suffixes,
        "Exit allowlist suffixes (comma-separated)",
        "example.com"
      )
      |> parse_csv_list()

    if exit_allowed_host_suffixes == [] do
      raise ArgumentError, "exit allowlist suffixes must not be empty"
    end

    config_dir = Path.join(out_dir, "config")
    env_dir = Path.join(out_dir, "env")
    generated_dir = Path.join(out_dir, "generated")
    secrets_dir = Path.join(generated_dir, "secrets")
    bootstrap_dir = Path.join(out_dir, "bootstrap")
    config_path = Path.join(config_dir, "deployment.yml")
    bootstrap_output_path = Path.join(bootstrap_dir, "bootstrap.json")

    raw_config =
      build_raw_config(
        now_unix,
        suffix,
        service_id,
        gateway_zone,
        fronting_public_udp_port,
        owner_bind_ip,
        owner_mesh_ip,
        forwarder_mesh_ip,
        exit_mesh_ip,
        exit_allowed_host_suffixes,
        imported_bootstrap
      )

    config = DeploymentConfig.normalize(raw_config)
    yaml = yaml_text(raw_config)

    write_text!(config_path, yaml, force?)
    SecretOps.init!(config, generated_dir, force: force?)

    bootstrap_result =
      case imported_bootstrap do
        nil ->
          BootstrapOps.generate!(config, secrets_dir, bootstrap_output_path)

        imported ->
          write_text!(bootstrap_output_path, imported.canonical_bytes, force?)

          %{
            bootstrap_path: bootstrap_output_path,
            bootstrap_uri: bootstrap_uri,
            record_id: imported.record_id,
            subject_id: imported.subject_id,
            issuer_id: imported.issuer_id
          }
      end

    env_paths =
      for role <- DeploymentConfig.role_names(config), into: %{} do
        env_path = Path.join(env_dir, "#{role}.env")

        env_text =
          config
          |> DeploymentConfig.render_env(role, secrets_dir)
          |> Enum.sort_by(fn {key, _value} -> key end)
          |> Enum.map_join("\n", fn {key, value} -> "#{key}=#{value}" end)
          |> Kernel.<>("\n")

        write_text!(env_path, env_text, force?)
        {role, env_path}
      end

    %{
      setup_profile: Atom.to_string(profile),
      config_path: config_path,
      generated_dir: generated_dir,
      secrets_dir: secrets_dir,
      bootstrap_path: bootstrap_result.bootstrap_path,
      bootstrap_uri: bootstrap_result.bootstrap_uri,
      env_paths: stringify_keys(env_paths),
      fronting_contract: DeploymentConfig.fronting_contract(config),
      bootstrap_source: if(imported_bootstrap, do: "imported_uri", else: "generated")
    }
  end

  defp build_raw_config(
         now_unix,
         suffix,
         service_id,
         gateway_zone,
         fronting_public_udp_port,
         owner_bind_ip,
         owner_mesh_ip,
         forwarder_mesh_ip,
         exit_mesh_ip,
         exit_allowed_host_suffixes,
         imported_bootstrap
       ) do
    %{
      "version" => 1,
      "service" => %{
        "service_id" => service_id,
        "bootstrap_path" => "/etc/saffron/bootstrap.json",
        "operator_state_dir" => "/var/lib/saffron/operator_state",
        "metrics_snapshot_path" => "/var/lib/saffron/operator_state/metrics_snapshot.json"
      },
      "bootstrap" => %{
        "issuer_id" => (imported_bootstrap && imported_bootstrap.issuer_id) || "issuer-#{suffix}",
        "issuer_key_id" =>
          (imported_bootstrap && imported_bootstrap.issuer_key_id) || "issuer-ed25519-#{suffix}",
        "subject_id" => (imported_bootstrap && imported_bootstrap.subject_id) || service_id,
        "record_id" =>
          (imported_bootstrap && imported_bootstrap.record_id) || "bootstrap-#{suffix}",
        "issued_at" => now_unix,
        "not_before" => now_unix,
        "not_after" => now_unix + 31_536_000,
        "profile_default" => "P-STEADY",
        "profile_allowlist" => ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"],
        "carrier_allowlist" => ["dns-encrypted"],
        "session_recovery_allowed" => true,
        "allow_session_recovery" => true,
        "mesh_forwarding" => true,
        "issuer_public_key_hex" => imported_bootstrap && imported_bootstrap.issuer_public_key_hex
      },
      "gateway" => %{
        "gateway_id" =>
          (imported_bootstrap && imported_bootstrap.gateway_id) || "gw-owner-#{suffix}",
        "gateway_key_id" => "gateway-seed-#{suffix}",
        "zone" => gateway_zone,
        "bind_ip" => owner_bind_ip,
        "port" => 5300,
        "fronting_mode" => "dns_fronted",
        "fronting_public_udp_port" => fronting_public_udp_port,
        "fronting_tcp_capable" => true
      },
      "mesh" => %{
        "topology_generation" => "topology-#{suffix}",
        "identity_generation" => "mesh-identity-#{suffix}"
      },
      "roles" => %{
        "owner" => %{
          "node_name" => "saffron-owner@owner.local",
          "node_id_ref" => 17,
          "listen_ip" => owner_mesh_ip,
          "listen_port" => 41010,
          "identity_key_id" => "mesh-owner-#{suffix}"
        },
        "forwarder" => %{
          "node_name" => "saffron-forwarder@forwarder.local",
          "node_id_ref" => 34,
          "listen_ip" => forwarder_mesh_ip,
          "listen_port" => 41020,
          "identity_key_id" => "mesh-forwarder-#{suffix}"
        },
        "exit" => %{
          "node_name" => "saffron-exit@exit.local",
          "node_id_ref" => 51,
          "listen_ip" => exit_mesh_ip,
          "listen_port" => 41030,
          "identity_key_id" => "mesh-exit-#{suffix}",
          "exit_policy" => %{
            "allowed_host_suffixes" => exit_allowed_host_suffixes,
            "allowed_ports" => [80, 443],
            "allowed_schemes" => ["http", "https"],
            "allow_literal_ips" => false,
            "denied_cidrs" => ["127.0.0.0/8", "10.0.0.0/8"]
          }
        }
      }
    }
  end

  defp yaml_text(raw_config) do
    roles = raw_config["roles"]
    exit_policy = roles["exit"]["exit_policy"]

    """
    version: 1

    service:
      service_id: "#{raw_config["service"]["service_id"]}"
      bootstrap_path: "#{raw_config["service"]["bootstrap_path"]}"
      operator_state_dir: "#{raw_config["service"]["operator_state_dir"]}"
      metrics_snapshot_path: "#{raw_config["service"]["metrics_snapshot_path"]}"

    bootstrap:
      issuer_id: "#{raw_config["bootstrap"]["issuer_id"]}"
      issuer_key_id: "#{raw_config["bootstrap"]["issuer_key_id"]}"
      subject_id: "#{raw_config["bootstrap"]["subject_id"]}"
      record_id: "#{raw_config["bootstrap"]["record_id"]}"
      issued_at: #{raw_config["bootstrap"]["issued_at"]}
      not_before: #{raw_config["bootstrap"]["not_before"]}
      not_after: #{raw_config["bootstrap"]["not_after"]}
      profile_default: "#{raw_config["bootstrap"]["profile_default"]}"
      profile_allowlist:
    #{yaml_list(raw_config["bootstrap"]["profile_allowlist"], 4)}
      carrier_allowlist:
    #{yaml_list(raw_config["bootstrap"]["carrier_allowlist"], 4)}
      session_recovery_allowed: true
      allow_session_recovery: true
      mesh_forwarding: true

    gateway:
      gateway_id: "#{raw_config["gateway"]["gateway_id"]}"
      gateway_key_id: "#{raw_config["gateway"]["gateway_key_id"]}"
      zone: "#{raw_config["gateway"]["zone"]}"
      bind_ip: "#{raw_config["gateway"]["bind_ip"]}"
      port: #{raw_config["gateway"]["port"]}
      fronting_mode: "#{raw_config["gateway"]["fronting_mode"]}"
      fronting_public_udp_port: #{raw_config["gateway"]["fronting_public_udp_port"]}
      fronting_tcp_capable: true

    mesh:
      topology_generation: "#{raw_config["mesh"]["topology_generation"]}"
      identity_generation: "#{raw_config["mesh"]["identity_generation"]}"

    roles:
      owner:
        node_name: "#{roles["owner"]["node_name"]}"
        node_id_ref: #{roles["owner"]["node_id_ref"]}
        listen_ip: "#{roles["owner"]["listen_ip"]}"
        listen_port: #{roles["owner"]["listen_port"]}
        identity_key_id: "#{roles["owner"]["identity_key_id"]}"

      forwarder:
        node_name: "#{roles["forwarder"]["node_name"]}"
        node_id_ref: #{roles["forwarder"]["node_id_ref"]}
        listen_ip: "#{roles["forwarder"]["listen_ip"]}"
        listen_port: #{roles["forwarder"]["listen_port"]}
        identity_key_id: "#{roles["forwarder"]["identity_key_id"]}"

      exit:
        node_name: "#{roles["exit"]["node_name"]}"
        node_id_ref: #{roles["exit"]["node_id_ref"]}
        listen_ip: "#{roles["exit"]["listen_ip"]}"
        listen_port: #{roles["exit"]["listen_port"]}
        identity_key_id: "#{roles["exit"]["identity_key_id"]}"
        exit_policy:
          allowed_host_suffixes:
    #{yaml_list(exit_policy["allowed_host_suffixes"], 6)}
          allowed_ports:
    #{yaml_list(exit_policy["allowed_ports"], 6)}
          allowed_schemes:
    #{yaml_list(exit_policy["allowed_schemes"], 6)}
          allow_literal_ips: false
          denied_cidrs:
    #{yaml_list(exit_policy["denied_cidrs"], 6)}
    """
  end

  defp yaml_list(values, indent) do
    prefix = String.duplicate(" ", indent)
    Enum.map_join(values, "\n", fn value -> "#{prefix}- #{yaml_scalar(value)}" end)
  end

  defp yaml_scalar(value) when is_binary(value), do: ~s("#{value}")
  defp yaml_scalar(value), do: to_string(value)

  defp write_text!(path, contents, force?) do
    File.mkdir_p!(Path.dirname(path))

    if File.exists?(path) and not force? do
      raise ArgumentError, "#{path} already exists; rerun with --force to overwrite"
    else
      File.write!(path, contents)
    end
  end

  defp stringify_keys(map) do
    for {key, value} <- map, into: %{} do
      {to_string(key), value}
    end
  end

  defp parse_csv_list(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp parse_positive_integer!(value, label) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> raise ArgumentError, "#{label} must be a positive integer"
    end
  end

  defp normalize_profile!("docker"), do: :docker
  defp normalize_profile!("host"), do: :host
  defp normalize_profile!(:docker), do: :docker
  defp normalize_profile!(:host), do: :host

  defp normalize_profile!(other),
    do: raise(ArgumentError, "unsupported deployment profile #{other}")

  defp bootstrap_defaults_from_uri!(bootstrap_uri) do
    {:ok, canonical_bytes} = Bootstrap.canonical_bytes_from_uri(bootstrap_uri)
    decoded = Jason.decode!(canonical_bytes)
    first_gateway = get_in(decoded, ["payload", "gateway_list", Access.at(0)]) || %{}
    first_signature = get_in(decoded, ["signatures", Access.at(0)]) || %{}
    first_trusted_key = get_in(decoded, ["payload", "trusted_keys", Access.at(0)]) || %{}

    %{
      canonical_bytes: canonical_bytes,
      service_id: get_in(decoded, ["payload", "service_id"]),
      issuer_id: get_in(decoded, ["envelope", "bootstrap_issuer_id"]),
      issuer_key_id: first_signature["key_id"] || first_trusted_key["key_id"],
      issuer_public_key_hex: first_trusted_key["public_key_hex"],
      subject_id: get_in(decoded, ["envelope", "subject_id"]),
      record_id: get_in(decoded, ["envelope", "record_id"]),
      gateway_id: first_gateway["gateway_id"]
    }
  end

  defp prompt_value(prompt, id, question, default) do
    case prompt.(id, question, default) do
      nil ->
        default

      value when is_binary(value) ->
        case String.trim(value) do
          "" -> default
          trimmed -> trimmed
        end

      other ->
        raise ArgumentError, "prompt #{id} returned unsupported value #{inspect(other)}"
    end
  end

  defp default_prompt(_id, question, default) do
    "#{question} [#{default}]: "
    |> IO.gets()
  end
end

defmodule SaffronServer.Operator.CLITest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Operator.CLI
  alias SaffronServer.Operator.FrontingValidator

  setup do
    dir =
      Path.join(System.tmp_dir!(), "saffron-operator-cli-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    config_path = Path.join(dir, "deployment.yml")
    File.write!(config_path, deployment_yaml(dir))

    {:ok, dir: dir, config_path: config_path}
  end

  test "secret init, bootstrap generation, and env rendering round-trip through the CLI", %{
    dir: dir,
    config_path: config_path
  } do
    generated_dir = Path.join(dir, "generated")
    secrets_dir = Path.join(generated_dir, "secrets")

    assert {:ok, secret_json} =
             CLI.run(["secret", "init", "--config", config_path, "--out-dir", generated_dir])

    secret_result = Jason.decode!(secret_json)
    assert secret_result["secrets_dir"] == secrets_dir
    assert File.exists?(Path.join(secrets_dir, "gateway_seed.hex"))
    assert File.exists?(Path.join(secrets_dir, "issuer_seed.hex"))
    assert File.exists?(Path.join(secrets_dir, "owner_mesh_identity.hex"))

    assert {:ok, bootstrap_json} =
             CLI.run([
               "bootstrap",
               "generate",
               "--config",
               config_path,
               "--secrets-dir",
               secrets_dir
             ])

    bootstrap_result = Jason.decode!(bootstrap_json)
    bootstrap_path = bootstrap_result["bootstrap_path"]

    assert File.exists?(bootstrap_path)
    assert String.starts_with?(bootstrap_result["bootstrap_uri"], "saffron://")

    assert {:ok, bootstrap_uri_json} =
             CLI.run(["bootstrap", "uri", "--path", bootstrap_path])

    assert Jason.decode!(bootstrap_uri_json)["bootstrap_uri"] == bootstrap_result["bootstrap_uri"]

    assert {:ok, env_text} =
             CLI.run([
               "config",
               "render",
               "--config",
               config_path,
               "--role",
               "owner",
               "--secrets-dir",
               secrets_dir
             ])

    owner_env = parse_env(env_text)
    assert owner_env["SAFFRON_SERVER_NODE_ROLE"] == "owner"
    assert owner_env["SAFFRON_SERVER_GATEWAY_ZONE"] == "saffron.test"
    assert String.length(owner_env["SAFFRON_SERVER_ISSUER_PUBLIC_KEY_HEX"]) == 64

    assert {:ok, summary_json} =
             CLI.run(["config", "render", "--config", config_path, "--format", "summary"])

    assert %{"service_id" => "svc-test-01"} = Jason.decode!(summary_json)
  end

  test "fronting validator succeeds against a bounded UDP DNS responder" do
    parent = self()

    responder =
      spawn_link(fn ->
        {:ok, socket} = :gen_udp.open(0, [:binary, active: true, ip: {127, 0, 0, 1}])
        {:ok, {{127, 0, 0, 1}, port}} = :inet.sockname(socket)
        send(parent, {:udp_responder_ready, port})
        receive_dns_probe(socket)
      end)

    assert_receive {:udp_responder_ready, port}
    on_exit(fn -> Process.exit(responder, :kill) end)

    result = FrontingValidator.validate(%{host: {127, 0, 0, 1}, port: port, zone: "saffron.test"})

    assert result.status == :ok
    assert result.response_kind == :empty_answer

    assert {:ok, validate_json} =
             CLI.run([
               "fronting",
               "validate",
               "--host",
               "127.0.0.1",
               "--port",
               Integer.to_string(port),
               "--zone",
               "saffron.test"
             ])

    assert Jason.decode!(validate_json)["status"] == "ok"
  end

  test "fronting validate rejects incomplete manual arguments" do
    assert {:error, message} = CLI.run(["fronting", "validate", "--host", "127.0.0.1"])
    assert message =~ "requires --config or all of --host, --port, and --zone"
  end

  defp receive_dns_probe(socket) do
    receive do
      {:udp, ^socket, ip, port, packet} ->
        {:ok,
         {:dns_rec, {:dns_header, dns_id, _qr, _opcode, _aa, _tc, rd, _ra, _pr, _rcode}, queries,
          _answers, _ns, _ar}} =
          :inet_dns.decode(packet)

        response =
          :inet_dns.make_msg(
            header: :inet_dns.make_header(id: dns_id, qr: true, aa: true, rd: rd),
            qdlist: queries,
            anlist: []
          )
          |> :inet_dns.encode()

        :ok = :gen_udp.send(socket, ip, port, response)
        receive_dns_probe(socket)
    end
  end

  defp parse_env(text) do
    text
    |> String.split("\n", trim: true)
    |> Map.new(fn line ->
      [key, value] = String.split(line, "=", parts: 2)
      {key, value}
    end)
  end

  defp deployment_yaml(dir) do
    now = System.system_time(:second)
    bootstrap_path = Path.join(dir, "bootstrap.json")
    operator_state_dir = Path.join(dir, "operator_state")
    metrics_snapshot_path = Path.join(operator_state_dir, "metrics_snapshot.json")

    """
    version: 1

    service:
      service_id: "svc-test-01"
      bootstrap_path: "#{bootstrap_path}"
      operator_state_dir: "#{operator_state_dir}"
      metrics_snapshot_path: "#{metrics_snapshot_path}"

    bootstrap:
      issuer_id: "issuer-test-01"
      issuer_key_id: "issuer-ed25519-test-01"
      subject_id: "svc-test-01"
      record_id: "bootstrap-test-01"
      issued_at: #{now}
      not_before: #{now}
      not_after: #{now + 86_400}
      profile_default: "P-STEADY"
      profile_allowlist:
        - "P-SCARCE"
        - "P-STEADY"
        - "P-OPPORTUNISTIC"
      carrier_allowlist:
        - "dns-encrypted"
      session_recovery_allowed: true
      allow_session_recovery: true
      mesh_forwarding: true

    gateway:
      gateway_id: "gw-owner-test-01"
      gateway_key_id: "gateway-seed-test-01"
      zone: "saffron.test"
      bind_ip: "127.0.0.1"
      port: 5300
      fronting_mode: "dns_fronted"
      fronting_public_udp_port: 53
      fronting_tcp_capable: true

    mesh:
      topology_generation: "topology-test-01"
      identity_generation: "identity-test-01"

    roles:
      owner:
        node_name: "saffron-owner@test"
        node_id_ref: 17
        listen_ip: "127.0.0.1"
        listen_port: 41010
        identity_key_id: "mesh-owner-test-01"

      forwarder:
        node_name: "saffron-forwarder@test"
        node_id_ref: 34
        listen_ip: "127.0.0.1"
        listen_port: 41011
        identity_key_id: "mesh-forwarder-test-01"

      exit:
        node_name: "saffron-exit@test"
        node_id_ref: 51
        listen_ip: "127.0.0.1"
        listen_port: 41012
        identity_key_id: "mesh-exit-test-01"
        exit_policy:
          allowed_host_suffixes:
            - "example.com"
          allowed_ports:
            - 443
          allowed_schemes:
            - "https"
          allow_literal_ips: false
          denied_cidrs:
            - "127.0.0.0/8"
    """
  end
end

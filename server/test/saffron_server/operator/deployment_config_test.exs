defmodule SaffronServer.Operator.DeploymentConfigTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Operator.DeploymentConfig

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "saffron-operator-config-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    config_path = Path.join(dir, "deployment.yml")
    File.write!(config_path, deployment_yaml(dir))

    {:ok, dir: dir, config_path: config_path}
  end

  test "yaml deployment config normalizes into the expected operator model", %{
    config_path: config_path
  } do
    config = DeploymentConfig.load!(config_path)

    assert config.version == 1
    assert config.service.service_id == "svc-test-01"
    assert DeploymentConfig.role_names(config) == [:exit, :forwarder, :owner]
    assert DeploymentConfig.role_config!(config, "owner").node_id_ref == 17

    assert %{
             ingress_adapter: "SaffronServer.Gateway.DnsAdapter",
             zone: "saffron.test",
             bind_ip: "127.0.0.1",
             bind_port: 5300,
             fronting_mode: "dns_fronted",
             fronting_public_udp_port: 53,
             fronting_tcp_capable: true
           } = DeploymentConfig.fronting_contract(config)

    assert %{
             service_id: "svc-test-01",
             bootstrap_record_id: "bootstrap-test-01"
           } = DeploymentConfig.render_summary(config)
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

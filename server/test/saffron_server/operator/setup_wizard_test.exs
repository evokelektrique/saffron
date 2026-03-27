defmodule SaffronServer.Operator.SetupWizardTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Operator.SetupWizard

  test "interactive setup generates deployment artifacts from prompted answers" do
    dir =
      Path.join(System.tmp_dir!(), "saffron-setup-wizard-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    now = System.system_time(:second)

    answers = %{
      service_id: "svc-interactive-01",
      gateway_zone: "interactive.example.test",
      fronting_public_udp_port: "53",
      owner_bind_ip: "0.0.0.0",
      owner_mesh_ip: "10.0.0.11",
      forwarder_mesh_ip: "10.0.0.22",
      exit_mesh_ip: "10.0.0.33",
      exit_allowed_host_suffixes: "example.com,example.org"
    }

    result =
      SetupWizard.run!(dir,
        now_unix: now,
        prompt: fn id, _question, default -> Map.get(answers, id, default) end
      )

    assert result.setup_profile == "host"
    assert result.bootstrap_source == "generated"
    assert String.starts_with?(result.bootstrap_uri, "saffron://")
    assert File.exists?(result.config_path)
    assert File.exists?(result.bootstrap_path)
    assert File.exists?(Path.join(result.secrets_dir, "gateway_seed.hex"))
    assert File.exists?(result.env_paths["owner"])
    assert File.exists?(result.env_paths["forwarder"])
    assert File.exists?(result.env_paths["exit"])

    yaml = File.read!(result.config_path)
    assert yaml =~ ~s(service_id: "svc-interactive-01")
    assert yaml =~ ~s(zone: "interactive.example.test")

    owner_env = File.read!(result.env_paths["owner"])
    assert owner_env =~ "SAFFRON_SERVER_NODE_ROLE=owner"
    assert owner_env =~ "SAFFRON_SERVER_GATEWAY_ZONE=interactive.example.test"
  end

  test "interactive setup can seed bootstrap and trust material from a saffron uri" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "saffron-setup-wizard-import-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    now = System.system_time(:second)
    bootstrap = SaffronServer.Config.load!().bootstrap

    answers = %{
      gateway_zone: "imported.example.test",
      fronting_public_udp_port: "53",
      owner_bind_ip: "0.0.0.0",
      owner_mesh_ip: "10.1.0.11",
      forwarder_mesh_ip: "10.1.0.22",
      exit_mesh_ip: "10.1.0.33",
      exit_allowed_host_suffixes: "example.com"
    }

    result =
      SetupWizard.run!(dir,
        bootstrap_uri: SaffronServer.Bootstrap.uri(bootstrap),
        now_unix: now,
        prompt: fn id, _question, default -> Map.get(answers, id, default) end
      )

    assert result.bootstrap_source == "imported_uri"
    assert result.bootstrap_uri == SaffronServer.Bootstrap.uri(bootstrap)

    yaml = File.read!(result.config_path)
    assert yaml =~ ~s(service_id: "#{bootstrap.payload.service_id}")

    owner_env = File.read!(result.env_paths["owner"])
    assert owner_env =~ "SAFFRON_SERVER_ISSUER_SCOPE=#{bootstrap.envelope.bootstrap_issuer_id}"
  end
end

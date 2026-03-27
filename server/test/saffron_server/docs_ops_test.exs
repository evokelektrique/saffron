defmodule SaffronServer.DocsOpsTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  test "example config files load as valid config overlays" do
    for path <- [
          "examples/config/prototype_single_node.exs",
          "examples/config/prototype_mesh/owner.exs",
          "examples/config/prototype_mesh/forwarder.exs",
          "examples/config/prototype_mesh/exit.exs",
          "examples/config/production_fronted_template.exs"
        ] do
      config = Config.Reader.read!(Path.expand(path, File.cwd!()))

      assert Keyword.has_key?(config, :saffron_server)
      saffron = Keyword.fetch!(config, :saffron_server)
      assert Keyword.keyword?(saffron)
      assert Keyword.has_key?(saffron, :node)
      assert Keyword.has_key?(saffron, :mesh)
    end
  end

  test "deployment tutorial and packaging assets are present" do
    for path <- [
          "docs/deployment-tutorial.md",
          "Dockerfile",
          "deploy/docker-compose.production.yml",
          "deploy/yaml/production-three-role.example.yml",
          "deploy/env/owner.env.example",
          "deploy/env/forwarder.env.example",
          "deploy/env/exit.env.example",
          "deploy/systemd/saffron-server.service.example",
          "scripts/install_release.sh",
          "scripts/setup_gateway.sh",
          "scripts/docker_compose_up.sh"
        ] do
      assert File.exists?(Path.expand(path, File.cwd!()))
    end
  end

  test "deployment tutorial documents the bundled operator CLI and YAML flow" do
    tutorial = File.read!(Path.expand("docs/deployment-tutorial.md", File.cwd!()))

    assert tutorial =~ "./scripts/setup_gateway.sh"
    assert tutorial =~ "./scripts/docker_compose_up.sh"
    assert tutorial =~ "saffron-operator setup init"
    assert tutorial =~ "saffron-operator secret init"
    assert tutorial =~ "saffron-operator bootstrap generate"
    assert tutorial =~ "production-three-role.example.yml"
  end

  test "runtime env file exposes deployment bootstrap and exit policy overrides" do
    original_bootstrap_uri = System.get_env("SAFFRON_SERVER_BOOTSTRAP_URI")
    original_exit_suffixes = System.get_env("SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON")
    original_exit_ports = System.get_env("SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON")

    System.put_env("SAFFRON_SERVER_BOOTSTRAP_URI", "saffron://ZXhhbXBsZQ")
    System.put_env("SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON", "[\"example.com\"]")
    System.put_env("SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON", "[443]")

    on_exit(fn ->
      restore_env("SAFFRON_SERVER_BOOTSTRAP_URI", original_bootstrap_uri)
      restore_env("SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON", original_exit_suffixes)
      restore_env("SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON", original_exit_ports)
    end)

    config =
      Elixir.Config.Reader.read!(Path.expand("config/runtime.exs", File.cwd!()),
        env: :prod,
        target: :host
      )

    saffron = Keyword.fetch!(config, :saffron_server)

    assert {:bootstrap, bootstrap_values} =
             Enum.find(saffron, fn {key, _value} -> key == :bootstrap end)

    assert {:exit, exit_values} = Enum.find(saffron, fn {key, _value} -> key == :exit end)
    assert bootstrap_values[:uri] == "saffron://ZXhhbXBsZQ"
    assert exit_values[:allowed_host_suffixes] == ["example.com"]
    assert exit_values[:allowed_ports] == [443]
  end

  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)
end

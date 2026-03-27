defmodule SaffronServer.MixProject do
  use Mix.Project

  def project do
    [
      app: :saffron_server,
      name: "Saffron Server",
      version: "0.1.0",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      releases: releases(),
      escript: escript(),
      deps: deps(),
      aliases: aliases(),
      docs: docs()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :public_key],
      mod: {SaffronServer.Application, []}
    ]
  end

  defp deps do
    [
      {:thousand_island, "~> 1.0"},
      {:libcluster, "~> 3.5"},
      {:telemetry, "~> 1.3"},
      {:telemetry_metrics, "~> 1.1"},
      {:jason, "~> 1.4"},
      {:req, "~> 0.5"},
      {:yaml_elixir, "~> 2.11"},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp aliases do
    [
      "test.unit": ["cmd env MIX_ENV=test mix test --only unit"],
      "test.vectors": ["cmd env MIX_ENV=test mix test --only vector"],
      "test.integration": ["cmd env MIX_ENV=test mix test --only integration"],
      "test.sim": ["cmd env MIX_ENV=test mix test --only sim"],
      "test.load": ["cmd env MIX_ENV=test mix test --only load"],
      "test.chaos": ["cmd env MIX_ENV=test mix test --only chaos"],
      "test.acceptance": ["test.load", "test.chaos"],
      verify: [
        "format --check-formatted",
        "cmd rm -rf doc",
        "docs --warnings-as-errors",
        "test.unit",
        "test.vectors",
        "test.integration",
        "test.sim"
      ]
    ]
  end

  def cli do
    [
      preferred_envs: [
        {"saffron.sim", :dev},
        {"saffron.vectors.verify", :test}
      ]
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: [
        {"README.md", title: "Overview"},
        {"docs/local-runbook.md", title: "Local Runbook"},
        {"docs/deployment-tutorial.md", title: "Deployment Tutorial"},
        {"docs/testing-and-sim.md", title: "Testing And Simulation"},
        {"docs/config-examples.md", title: "Config Examples"}
      ],
      groups_for_modules: [
        Core: [
          SaffronServer.Core,
          SaffronServer.Core.Authentication.AuthorizationObject,
          SaffronServer.Core.Authentication.Establishment,
          SaffronServer.Core.Envelope,
          SaffronServer.Core.MeshChunk,
          SaffronServer.Core.Reassembly,
          SaffronServer.Core.ReplayWindow,
          SaffronServer.Core.FragmentBudget,
          SaffronServer.Core.AckRange,
          SaffronServer.Core.AckRangeSet,
          SaffronServer.Core.StateMachine.Gateway
        ],
        Gateway: [
          SaffronServer.Gateway,
          SaffronServer.Gateway.Coordinator,
          SaffronServer.Gateway.DnsAdapter,
          SaffronServer.Gateway.DnsListener,
          SaffronServer.Gateway.PendingAuthStore,
          SaffronServer.Gateway.RequestContext,
          SaffronServer.Gateway.PendingAuthContext,
          SaffronServer.Gateway.CarrierFragment,
          SaffronServer.Gateway.DownlinkItem,
          SaffronServer.Gateway.SessionState,
          SaffronServer.Gateway.Session,
          SaffronServer.Gateway.ResponseScheduler,
          SaffronServer.Gateway.Supervisor,
          SaffronServer.Gateway.SessionSupervisor
        ],
        Mesh: [
          SaffronServer.Mesh,
          SaffronServer.Mesh.Coordinator,
          SaffronServer.Mesh.RouteManager,
          SaffronServer.Mesh.ForwarderStore,
          SaffronServer.Mesh.OwnerSink,
          SaffronServer.Mesh.Peer,
          SaffronServer.Mesh.RouteContext,
          SaffronServer.Mesh.RouteInstall,
          SaffronServer.Mesh.Inflight,
          SaffronServer.Mesh.Supervisor
        ],
        Exit: [
          SaffronServer.Exit.Coordinator,
          SaffronServer.Exit.Binding,
          SaffronServer.Exit.HttpRequest,
          SaffronServer.Exit.HttpResponse,
          SaffronServer.Exit.Supervisor
        ],
        Simulation: [
          SaffronServer.Sim,
          SaffronServer.Sim.Coordinator,
          SaffronServer.Sim.Scenario,
          SaffronServer.Sim.Scenarios
        ],
        Runtime: [
          SaffronServer.Config,
          SaffronServer.Config.Provider,
          SaffronServer.Config.Runtime,
          SaffronServer.Config.Profile,
          SaffronServer.Config.Cluster,
          SaffronServer.Config.Node,
          SaffronServer.Config.Service,
          SaffronServer.Config.Metrics,
          SaffronServer.Cluster,
          SaffronServer.Metrics,
          SaffronServer.Metrics.Store,
          SaffronServer.SystemTables
        ]
      ]
    ]
  end

  defp releases do
    [
      saffron_server: [
        include_executables_for: [:unix],
        strip_beams: Mix.env() == :prod,
        steps: [:assemble, &copy_operator_cli/1]
      ]
    ]
  end

  defp escript do
    [
      app: nil,
      main_module: SaffronServer.Operator.CLI,
      name: "saffron-operator"
    ]
  end

  defp copy_operator_cli(release) do
    output = Path.expand("saffron-operator", File.cwd!())
    Mix.Task.reenable("escript.build")
    Mix.Tasks.Escript.Build.run(["--output", output])

    destination = Path.join(release.path, "bin/saffron-operator")
    File.cp!(output, destination)
    File.chmod!(destination, 0o755)
    release
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end

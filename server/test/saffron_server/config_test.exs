defmodule SaffronServer.ConfigTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Config
  alias SaffronServer.Bootstrap
  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.Crypto

  test "loads test runtime defaults with bootstrap-aligned steady profile" do
    config = Config.load!()

    assert config.posture == :prototype
    assert config.node.role == :owner_exit
    assert config.node.service_id == "main-network"
    assert config.bootstrap.payload.service_id == "main-network"
    assert config.bootstrap_state == :active
    assert config.bootstrap.envelope.bootstrap_issuer_id == "saffron-operator-a"
    assert config.profile.id == :p_steady
    assert config.profile.default_mode == :steady
    assert config.cluster.enabled == true
    assert config.metrics.enabled == true
    assert config.gateway.opts.zone == "saffron.test"
    assert config.gateway.opts.port == 0
    assert config.gateway.opts.fronting_mode == :direct_udp
    assert config.gateway.opts.fronting_tcp_capable == false
    assert config.gateway.opts.ingress_adapter == SaffronServer.Gateway.DnsAdapter
    assert config.gateway.opts.gateway_id == "gw-a"
    assert config.gateway.opts.issuer_key_id == "issuer-01"
    assert config.gateway.opts.issuer_scope == "saffron-operator-a"
    assert config.gateway.opts.upload_sink == SaffronServer.Mesh.OwnerSink
    assert byte_size(config.gateway.opts.gateway_seed) == 32
    assert byte_size(config.gateway.opts.issuer_public_key) == 32
    assert config.mesh.opts.listen_port == 0
    assert config.mesh.opts.allow_owner_exit_fallback == true
    assert config.exit.opts.max_active_bindings == 128
    assert config.exit.opts.max_request_bytes == 16_384
    assert config.exit.opts.allowed_schemes == [:http, :https]
    assert config.simulation.enabled == true
  end

  test "strict bootstrap fails without operator-supplied bootstrap input" do
    original_bootstrap = Application.get_env(:saffron_server, :bootstrap)

    Application.put_env(
      :saffron_server,
      :bootstrap,
      original_bootstrap
      |> Keyword.put(:strict_bootstrap, true)
      |> Keyword.delete(:path)
      |> Keyword.delete(:uri)
      |> Keyword.delete(:canonical_json)
      |> Keyword.delete(:record)
    )

    on_exit(fn ->
      Application.put_env(:saffron_server, :bootstrap, original_bootstrap)
    end)

    assert_raise ArgumentError,
                 ~r/strict_bootstrap requires operator-supplied bootstrap input/,
                 fn ->
                   Config.load!()
                 end
  end

  test "strict bootstrap succeeds with explicit record input" do
    original_bootstrap = Application.get_env(:saffron_server, :bootstrap)

    explicit_record = [
      strict_bootstrap: true,
      record: %{
        "envelope" => %{
          "record_version" => 1,
          "record_id" => "bootstrap-explicit-test",
          "issued_at" => 1_735_689_600,
          "not_before" => 1_735_689_600,
          "not_after" => 1_893_456_000,
          "bootstrap_issuer_id" => "saffron-operator-a",
          "subject_id" => "saffron-main"
        },
        "payload" => %{
          "service_id" => "main-network",
          "trusted_keys" => [
            %{
              "key_id" => "issuer-01",
              "algorithm_id" => "ed25519",
              "public_key_hex" => Base.encode16(:binary.copy(<<0x10>>, 32), case: :lower)
            }
          ],
          "gateway_list" => [
            %{
              "gateway_id" => "gw-a",
              "service_id" => "main-network",
              "path_family_set" => ["dns-ingress"],
              "priority_class" => 10,
              "validity_hint" => "current"
            }
          ],
          "profile_default" => "P-STEADY",
          "profile_allowlist" => ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"],
          "network_rules" => %{
            "carrier_allowlist" => ["dns-encrypted"],
            "session_recovery_allowed" => true,
            "max_attempts" => 1
          },
          "feature_flags" => %{
            "allow_session_recovery" => true,
            "mesh_forwarding" => true
          }
        },
        "signatures" => [
          %{
            "signer_id" => "saffron-operator-a",
            "algorithm_id" => "ed25519",
            "key_id" => "issuer-01"
          }
        ]
      }
    ]

    Application.put_env(
      :saffron_server,
      :bootstrap,
      Keyword.merge(original_bootstrap, explicit_record)
    )

    on_exit(fn ->
      Application.put_env(:saffron_server, :bootstrap, original_bootstrap)
    end)

    config = Config.load!()
    assert config.bootstrap.envelope.record_id == "bootstrap-explicit-test"
    assert config.bootstrap.payload.service_id == "main-network"
  end

  test "strict bootstrap succeeds with explicit uri input" do
    original_bootstrap = Application.get_env(:saffron_server, :bootstrap)
    original_runtime = Config.load!()
    bootstrap_uri = Bootstrap.uri(original_runtime.bootstrap)

    Application.put_env(
      :saffron_server,
      :bootstrap,
      original_bootstrap
      |> Keyword.put(:strict_bootstrap, true)
      |> Keyword.put(:uri, bootstrap_uri)
      |> Keyword.delete(:path)
      |> Keyword.delete(:canonical_json)
      |> Keyword.delete(:record)
    )

    on_exit(fn ->
      Application.put_env(:saffron_server, :bootstrap, original_bootstrap)
    end)

    config = Config.load!()

    assert config.bootstrap.envelope.record_id == original_runtime.bootstrap.envelope.record_id
    assert config.bootstrap.canonical_bytes == original_runtime.bootstrap.canonical_bytes
  end

  test "bootstrap policy rejects profiles outside the allowlist" do
    original_bootstrap = Application.get_env(:saffron_server, :bootstrap)
    original_profile = Application.get_env(:saffron_server, :profile)

    Application.put_env(
      :saffron_server,
      :bootstrap,
      Keyword.merge(original_bootstrap, profile_allowlist: ["P-SCARCE", "P-STEADY"])
    )

    Application.put_env(:saffron_server, :profile, :p_opportunistic)

    on_exit(fn ->
      Application.put_env(:saffron_server, :bootstrap, original_bootstrap)
      Application.put_env(:saffron_server, :profile, original_profile)
    end)

    assert_raise ArgumentError, ~r/not allowed by bootstrap policy/, fn ->
      Config.load!()
    end
  end

  test "profile presets are available for all standard profiles" do
    assert %Profile{id: :p_scarce, default_mode: :scarce} = Profile.preset!(:p_scarce)
    assert %Profile{id: :p_steady, default_mode: :steady} = Profile.preset!(:p_steady)

    assert %Profile{id: :p_opportunistic, default_mode: :opportunistic} =
             Profile.preset!(:p_opportunistic)
  end

  test "invalid profile fails early" do
    original = Application.get_env(:saffron_server, :profile)
    Application.put_env(:saffron_server, :profile, :bad_profile)

    on_exit(fn ->
      Application.put_env(:saffron_server, :profile, original)
    end)

    assert_raise ArgumentError, ~r/unsupported profile/, fn ->
      Config.load!()
    end
  end

  test "invalid cluster topologies fail early" do
    original = Application.get_env(:saffron_server, :cluster)
    Application.put_env(:saffron_server, :cluster, enabled: true, topologies: :bad_value)

    on_exit(fn ->
      Application.put_env(:saffron_server, :cluster, original)
    end)

    assert_raise ArgumentError, ~r/cluster topologies must be a list/, fn ->
      Config.load!()
    end
  end

  test "production posture loads with explicit bootstrap and production secret sources" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: false,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: false],
            simulation: [enabled: false]
          ],
          fn ->
            config = Config.load!()

            assert config.posture == :production
            assert config.gateway.opts.gateway_seed_source_kind == :env
            assert config.gateway.opts.issuer_seed_source_kind == :public_key_only
            assert config.gateway.opts.fronting_mode == :dns_fronted
            assert config.gateway.opts.fronting_public_udp_port == 53
            assert config.gateway.opts.fronting_tcp_capable == true
            assert config.mesh.opts.listen_port == 41_010
            assert config.mesh.opts.allow_owner_exit_fallback == false
            assert config.simulation.enabled == false
          end
        )
      end
    )
  end

  test "production posture rejects missing fronting and port ownership inputs" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: true,
              bind_ip: {10, 20, 0, 10},
              port: 0,
              zone: "production.example.test",
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: false],
            simulation: [enabled: false]
          ],
          fn ->
            assert_raise ArgumentError,
                         ~r/production posture requires explicit gateway.port/,
                         fn ->
                           Config.load!()
                         end
          end
        )
      end
    )
  end

  test "production posture rejects loopback listeners and mesh peers" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    peer_public_key_hex =
      :binary.copy(<<0x57>>, 32)
      |> Crypto.x25519_public_from_private()
      |> hex_encode()

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: true,
              bind_ip: {127, 0, 0, 1},
              port: 53,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 30, 0, 11},
              listen_port: 41_011,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: [
                [
                  node_id_ref: 0x22,
                  role: :forwarder,
                  host: {127, 0, 0, 1},
                  port: 41_012,
                  admission: :admitted,
                  topology_generation: "topology-generation-01",
                  accepted_identity_keys: [
                    [
                      key_id: "mesh-peer-forwarder-01",
                      generation: "mesh-generation-01",
                      public_key_hex: peer_public_key_hex
                    ]
                  ]
                ]
              ]
            ],
            exit: [enabled: false],
            simulation: [enabled: false]
          ],
          fn ->
            assert_raise ArgumentError,
                         ~r/production posture rejects loopback gateway.bind_ip/,
                         fn ->
                           Config.load!()
                         end
          end
        )
      end
    )
  end

  test "production posture rejects empty cluster topology lists and simulation enablement" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: true, topologies: []],
            gateway: [
              enabled: false,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: false],
            simulation: [enabled: true]
          ],
          fn ->
            assert_raise ArgumentError,
                         ~r/production posture rejects cluster.enabled with empty topologies/,
                         fn ->
                           Config.load!()
                         end
          end
        )
      end
    )
  end

  test "production exit posture requires explicit host suffix policy" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: false,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: true],
            simulation: [enabled: false]
          ],
          fn ->
            assert_raise ArgumentError,
                         ~r/requires exit.allowed_host_suffixes when exit.enabled is true/,
                         fn ->
                           Config.load!()
                         end
          end
        )
      end
    )
  end

  test "production exit posture defaults to https-only constrained egress" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :exit, name: "production-exit", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: false,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: true, allowed_host_suffixes: ["example.com"]],
            simulation: [enabled: false]
          ],
          fn ->
            config = Config.load!()
            assert config.exit.opts.allowed_schemes == [:https]
            assert config.exit.opts.allowed_ports == [443]
            assert config.exit.opts.allow_literal_ips == false
            assert config.exit.opts.redirect_limit == 3
            assert config.exit.opts.denied_cidrs != []
          end
        )
      end
    )
  end

  test "secret source telemetry records load success and load failure" do
    handler_id = "config-secret-source-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach_many(
        handler_id,
        [
          [:saffron_server, :config, :secret_source_loaded],
          [:saffron_server, :config, :secret_source_failure]
        ],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    gateway_seed_path =
      Path.join(System.tmp_dir!(), "gateway-seed-#{System.unique_integer([:positive])}.hex")

    File.write!(gateway_seed_path, String.duplicate("34", 32))
    File.chmod!(gateway_seed_path, 0o600)
    on_exit(fn -> File.rm_rf(gateway_seed_path) end)

    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(%{"SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)}, fn ->
      with_server_env(
        [
          posture: :production,
          node: [role: :owner, name: "production-owner", service_id: "production-network"],
          bootstrap: [
            path: bootstrap_path,
            strict_bootstrap: true,
            bootstrap_issuer_id: "production-issuer",
            trusted_signer_id: "production-issuer",
            trusted_key_id: "issuer-production-01"
          ],
          cluster: [enabled: false, topologies: []],
          gateway: [
            enabled: true,
            bind_ip: {10, 20, 0, 10},
            port: 53_053,
            zone: "production.example.test",
            fronting_mode: :dns_fronted,
            fronting_public_udp_port: 53,
            fronting_tcp_capable: true,
            gateway_id: "gw-production",
            gateway_key_id: "gw-production-01",
            issuer_scope: "production-issuer",
            issuer_key_id: "issuer-production-01",
            issuer_public_key_hex: issuer_public_key_hex,
            gateway_seed_source: {:file, gateway_seed_path}
          ],
          mesh: [
            enabled: true,
            listen_ip: {10, 20, 0, 11},
            listen_port: 41_010,
            identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
            identity_key_id: "mesh-key-production-01",
            identity_generation: "mesh-generation-01",
            topology_generation: "topology-generation-01",
            peers: production_mesh_peers()
          ],
          exit: [enabled: false],
          simulation: [enabled: false]
        ],
        fn ->
          _config = Config.load!()

          assert_receive {
            :telemetry_event,
            [:saffron_server, :config, :secret_source_loaded],
            %{count: 1},
            %{name: :gateway_seed_hex, source_kind: :file}
          }
        end
      )

      with_server_env(
        [
          posture: :production,
          node: [role: :owner, name: "production-owner", service_id: "production-network"],
          bootstrap: [
            path: bootstrap_path,
            strict_bootstrap: true,
            bootstrap_issuer_id: "production-issuer",
            trusted_signer_id: "production-issuer",
            trusted_key_id: "issuer-production-01"
          ],
          cluster: [enabled: false, topologies: []],
          gateway: [
            enabled: true,
            bind_ip: {10, 20, 0, 10},
            port: 53_053,
            zone: "production.example.test",
            fronting_mode: :dns_fronted,
            fronting_public_udp_port: 53,
            fronting_tcp_capable: true,
            gateway_id: "gw-production",
            gateway_key_id: "gw-production-01",
            issuer_scope: "production-issuer",
            issuer_key_id: "issuer-production-01",
            issuer_public_key_hex: issuer_public_key_hex,
            gateway_seed_source: {:env, "SAFFRON_TEST_MISSING_GATEWAY_SEED"}
          ],
          mesh: [
            enabled: true,
            listen_ip: {10, 20, 0, 11},
            listen_port: 41_010,
            identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
            identity_key_id: "mesh-key-production-01",
            identity_generation: "mesh-generation-01",
            topology_generation: "topology-generation-01",
            peers: production_mesh_peers()
          ],
          exit: [enabled: false],
          simulation: [enabled: false]
        ],
        fn ->
          assert_raise ArgumentError, ~r/SAFFRON_TEST_MISSING_GATEWAY_SEED is not set/, fn ->
            Config.load!()
          end

          assert_receive {
            :telemetry_event,
            [:saffron_server, :config, :secret_source_failure],
            %{count: 1},
            %{name: :gateway_seed_hex, reason: :missing_env_secret}
          }
        end
      )
    end)
  end

  test "production rejects weakly protected mesh identity key files" do
    mesh_identity_path =
      Path.join(System.tmp_dir!(), "mesh-identity-#{System.unique_integer([:positive])}.hex")

    File.write!(mesh_identity_path, String.duplicate("56", 32))
    File.chmod!(mesh_identity_path, 0o644)
    on_exit(fn -> File.rm_rf(mesh_identity_path) end)

    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(%{"SAFFRON_TEST_GATEWAY_SEED" => String.duplicate("34", 32)}, fn ->
      with_server_env(
        [
          posture: :production,
          node: [role: :owner, name: "production-owner", service_id: "production-network"],
          bootstrap: [
            path: bootstrap_path,
            strict_bootstrap: true,
            bootstrap_issuer_id: "production-issuer",
            trusted_signer_id: "production-issuer",
            trusted_key_id: "issuer-production-01"
          ],
          cluster: [enabled: false, topologies: []],
          gateway: [
            enabled: true,
            bind_ip: {10, 20, 0, 10},
            port: 53_053,
            zone: "production.example.test",
            fronting_mode: :dns_fronted,
            fronting_public_udp_port: 53,
            fronting_tcp_capable: true,
            gateway_id: "gw-production",
            gateway_key_id: "gw-production-01",
            issuer_scope: "production-issuer",
            issuer_key_id: "issuer-production-01",
            issuer_public_key_hex: issuer_public_key_hex,
            gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
          ],
          mesh: [
            enabled: true,
            listen_ip: {10, 20, 0, 11},
            listen_port: 41_010,
            identity_private_key_source: {:file, mesh_identity_path},
            identity_key_id: "mesh-key-production-01",
            identity_generation: "mesh-generation-01",
            topology_generation: "topology-generation-01",
            peers: production_mesh_peers()
          ],
          exit: [enabled: false],
          simulation: [enabled: false]
        ],
        fn ->
          assert_raise ArgumentError, ~r/must not be group\/world accessible/, fn ->
            Config.load!()
          end
        end
      )
    end)
  end

  test "production posture rejects node.role :owner_exit" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [
              role: :owner_exit,
              name: "production-owner-exit",
              service_id: "production-network"
            ],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: true,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: production_mesh_peers()
            ],
            exit: [enabled: false],
            simulation: [enabled: false]
          ],
          fn ->
            assert_raise ArgumentError, ~r/rejects node.role :owner_exit/, fn ->
              Config.load!()
            end
          end
        )
      end
    )
  end

  test "production posture requires owner nodes to enroll admitted forwarder and exit peers" do
    gateway_seed_hex = String.duplicate("34", 32)
    issuer_seed = :binary.copy(<<0x45>>, 32)
    issuer_public_key_hex = issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()

    bootstrap_path =
      write_bootstrap_fixture!(
        "production-network",
        "gw-production",
        "production-issuer",
        "issuer-production-01",
        issuer_seed
      )

    on_exit(fn -> File.rm_rf(bootstrap_path) end)

    with_system_env(
      %{
        "SAFFRON_TEST_GATEWAY_SEED" => gateway_seed_hex,
        "SAFFRON_TEST_MESH_IDENTITY" => String.duplicate("56", 32)
      },
      fn ->
        with_server_env(
          [
            posture: :production,
            node: [role: :owner, name: "production-owner", service_id: "production-network"],
            bootstrap: [
              path: bootstrap_path,
              strict_bootstrap: true,
              bootstrap_issuer_id: "production-issuer",
              trusted_signer_id: "production-issuer",
              trusted_key_id: "issuer-production-01"
            ],
            cluster: [enabled: false, topologies: []],
            gateway: [
              enabled: true,
              bind_ip: {10, 20, 0, 10},
              port: 53_053,
              zone: "production.example.test",
              fronting_mode: :dns_fronted,
              fronting_public_udp_port: 53,
              fronting_tcp_capable: true,
              gateway_id: "gw-production",
              gateway_key_id: "gw-production-01",
              issuer_scope: "production-issuer",
              issuer_key_id: "issuer-production-01",
              issuer_public_key_hex: issuer_public_key_hex,
              gateway_seed_source: {:env, "SAFFRON_TEST_GATEWAY_SEED"}
            ],
            mesh: [
              enabled: true,
              listen_ip: {10, 20, 0, 11},
              listen_port: 41_010,
              identity_private_key_source: {:env, "SAFFRON_TEST_MESH_IDENTITY"},
              identity_key_id: "mesh-key-production-01",
              identity_generation: "mesh-generation-01",
              topology_generation: "topology-generation-01",
              peers: Enum.reject(production_mesh_peers(), &(&1[:role] == :exit))
            ],
            exit: [enabled: false],
            simulation: [enabled: false]
          ],
          fn ->
            assert_raise ArgumentError, ~r/enroll at least one admitted exit peer/, fn ->
              Config.load!()
            end
          end
        )
      end
    )
  end

  test "bootstrap status exposes staged replacement candidates" do
    original_bootstrap = SaffronServer.config().bootstrap

    on_exit(fn ->
      assert {:ok, _runtime} =
               SaffronServer.reload_bootstrap(canonical_json: original_bootstrap.canonical_bytes)
    end)

    candidate_record =
      original_bootstrap.canonical_bytes
      |> Jason.decode!()
      |> put_in(["envelope", "record_id"], "bootstrap-config-status-01")
      |> put_in(["envelope", "issued_at"], original_bootstrap.envelope.issued_at + 30)
      |> put_in(["envelope", "not_before"], original_bootstrap.envelope.issued_at + 30)
      |> put_in(["envelope", "not_after"], original_bootstrap.envelope.not_after + 30)
      |> strip_signature_values()

    assert {:ok, %{record_id: "bootstrap-config-status-01"}} =
             SaffronServer.stage_bootstrap(record: candidate_record)

    assert %{bootstrap_candidates: candidates} = SaffronServer.bootstrap_status()
    assert Enum.any?(candidates, &(&1.record_id == "bootstrap-config-status-01"))
  end

  defp strip_signature_values(%{"signatures" => signatures} = record) do
    Map.put(
      record,
      "signatures",
      Enum.map(signatures, &Map.drop(&1, ["signature_value", "signature_value_hex"]))
    )
  end

  defp production_mesh_peers do
    [
      [
        node_id_ref: 0x22,
        role: :forwarder,
        host: {10, 20, 0, 12},
        port: 41_012,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-peer-forwarder-01",
            generation: "mesh-generation-01",
            public_key_hex:
              :binary.copy(<<0x57>>, 32)
              |> Crypto.x25519_public_from_private()
              |> hex_encode()
          ]
        ]
      ],
      [
        node_id_ref: 0x33,
        role: :exit,
        host: {10, 20, 0, 13},
        port: 41_013,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-peer-exit-01",
            generation: "mesh-generation-01",
            public_key_hex:
              :binary.copy(<<0x58>>, 32)
              |> Crypto.x25519_public_from_private()
              |> hex_encode()
          ]
        ]
      ]
    ]
  end

  defp with_server_env(overrides, fun) do
    overrides =
      if Keyword.get(overrides, :posture) == :production do
        operator_state_dir =
          Path.join(
            System.tmp_dir!(),
            "saffron-config-test-operator-state-#{System.unique_integer([:positive])}"
          )

        metrics_snapshot_path = Path.join(operator_state_dir, "metrics_snapshot.json")

        overrides
        |> Keyword.put_new(:operator_state,
          enabled: true,
          dir: operator_state_dir,
          snapshot_file: "operator_state.json",
          events_file: "operator_events.jsonl",
          max_events: 128
        )
        |> Keyword.put_new(:metrics,
          enabled: true,
          snapshot_enabled: true,
          snapshot_path: metrics_snapshot_path,
          snapshot_interval_ms: 1_000
        )
      else
        overrides
      end

    keys = Keyword.keys(overrides)

    original =
      for key <- keys, into: %{} do
        {key, Application.get_env(:saffron_server, key)}
      end

    Enum.each(overrides, fn {key, value} ->
      Application.put_env(:saffron_server, key, value)
    end)

    try do
      fun.()
    after
      Enum.each(original, fn
        {key, nil} -> Application.delete_env(:saffron_server, key)
        {key, value} -> Application.put_env(:saffron_server, key, value)
      end)
    end
  end

  defp with_system_env(overrides, fun) do
    original =
      for {key, _value} <- overrides, into: %{} do
        {key, System.get_env(key)}
      end

    Enum.each(overrides, fn {key, value} ->
      System.put_env(key, value)
    end)

    try do
      fun.()
    after
      Enum.each(original, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end
  end

  defp write_bootstrap_fixture!(service_id, gateway_id, issuer_scope, issuer_key_id, issuer_seed) do
    bootstrap =
      Bootstrap.from_source!(
        %{
          "envelope" => %{
            "record_version" => 1,
            "record_id" => "bootstrap-#{System.unique_integer([:positive])}",
            "issued_at" => 1_735_689_600,
            "not_before" => 1_735_689_600,
            "not_after" => 1_893_456_000,
            "bootstrap_issuer_id" => issuer_scope,
            "subject_id" => "#{service_id}-subject"
          },
          "payload" => %{
            "service_id" => service_id,
            "trusted_keys" => [
              %{
                "key_id" => issuer_key_id,
                "algorithm_id" => "ed25519",
                "public_key_hex" =>
                  issuer_seed |> Crypto.ed25519_public_from_seed() |> hex_encode()
              }
            ],
            "gateway_list" => [
              %{
                "gateway_id" => gateway_id,
                "service_id" => service_id,
                "path_family_set" => ["dns-ingress"],
                "priority_class" => 10,
                "validity_hint" => "current"
              }
            ],
            "profile_default" => "P-STEADY",
            "profile_allowlist" => ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"],
            "network_rules" => %{
              "carrier_allowlist" => ["dns-encrypted"],
              "session_recovery_allowed" => true,
              "max_attempts" => 1
            },
            "feature_flags" => %{
              "allow_session_recovery" => true,
              "mesh_forwarding" => true
            }
          },
          "signatures" => [
            %{
              "signer_id" => issuer_scope,
              "algorithm_id" => "ed25519",
              "key_id" => issuer_key_id
            }
          ]
        },
        issuer_seed: issuer_seed,
        issuer_signer_id: issuer_scope,
        issuer_key_id: issuer_key_id,
        require_gateway_id: gateway_id,
        require_service_id: service_id,
        require_carrier: "dns-encrypted",
        require_issuer_scope: issuer_scope
      )

    path = Path.join(System.tmp_dir!(), "bootstrap-#{System.unique_integer([:positive])}.json")
    File.write!(path, bootstrap.canonical_bytes)
    path
  end

  defp hex_encode(bytes) do
    Base.encode16(bytes, case: :lower)
  end
end

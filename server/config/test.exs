import Config

config :logger, level: :warning

config :saffron_server,
  posture: :prototype,
  node: [
    role: :owner_exit,
    name: "owner-exit-test",
    service_id: "main-network"
  ],
  bootstrap: [
    bootstrap_issuer_id: "saffron-operator-a",
    subject_id: "saffron-main",
    record_id: "bootstrap-local-default",
    strict_bootstrap: false,
    path: nil,
    trusted_signer_id: "saffron-operator-a",
    trusted_key_id: "issuer-01",
    issuer_seed_hex: String.duplicate("10", 32)
  ],
  cluster: [
    enabled: true,
    topologies: []
  ],
  operator_state: [
    enabled: false,
    dir: nil,
    snapshot_file: "operator_state.json",
    events_file: "operator_events.jsonl",
    max_events: 128
  ],
  metrics: [
    enabled: true,
    snapshot_enabled: false,
    snapshot_path: nil,
    snapshot_interval_ms: 1_000
  ],
  gateway: [
    bind_ip: {127, 0, 0, 1},
    port: 0,
    zone: "saffron.test",
    fronting_mode: :direct_udp,
    fronting_public_udp_port: nil,
    fronting_tcp_capable: false,
    gateway_id: "gw-a",
    gateway_key_id: "gw-01",
    issuer_key_id: "issuer-01",
    issuer_scope: "saffron-operator-a",
    gateway_seed_source: nil,
    issuer_public_key_hex: nil,
    gateway_seed_hex: String.duplicate("12", 32),
    issuer_seed_hex: String.duplicate("10", 32)
  ],
  mesh: [
    listen_ip: {127, 0, 0, 1},
    listen_port: 0,
    identity_private_key_hex: String.duplicate("21", 32),
    identity_key_id: "mesh-key-test-01",
    identity_generation: "mesh-test-gen-01",
    topology_generation: "mesh-topology-test-01",
    peers: []
  ],
  simulation: [
    enabled: true
  ],
  exit: [
    enabled: true
  ]

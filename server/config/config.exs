import Config

config :saffron_server,
  posture: :production,
  node: [
    role: :owner,
    name: "owner-production",
    service_id: "production-network"
  ],
  bootstrap: [
    bootstrap_issuer_id: "production-issuer",
    subject_id: "saffron-production",
    record_id: "bootstrap-production-default",
    strict_bootstrap: true,
    path: "/etc/saffron/bootstrap.json",
    trusted_signer_id: "production-issuer",
    trusted_key_id: "issuer-production-01",
    profile_default: "P-STEADY",
    profile_allowlist: ["P-SCARCE", "P-STEADY", "P-OPPORTUNISTIC"],
    carrier_allowlist: ["dns-encrypted"],
    session_recovery_allowed: true,
    allow_session_recovery: true,
    mesh_forwarding: true
  ],
  cluster: [
    enabled: false,
    topologies: []
  ],
  operator_state: [
    enabled: true,
    dir: "/var/lib/saffron/operator_state",
    snapshot_file: "operator_state.json",
    events_file: "operator_events.jsonl",
    max_events: 1024
  ],
  metrics: [
    enabled: true,
    snapshot_enabled: true,
    snapshot_path: "/var/lib/saffron/operator_state/metrics_snapshot.json",
    snapshot_interval_ms: 15_000
  ],
  gateway: [
    enabled: true,
    bind_ip: {192, 0, 2, 10},
    port: 5300,
    zone: "production.example.test",
    fronting_mode: :dns_fronted,
    fronting_public_udp_port: 53,
    fronting_tcp_capable: true,
    max_dns_payload_bytes: 1024,
    qname_label_max: 48,
    pending_auth_limit: 32,
    max_sessions: 128,
    pending_auth_ttl_ms: 4000,
    empty_answer_ttl: 0,
    txt_answer_ttl: 5,
    upload_sink: SaffronServer.Mesh.OwnerSink,
    gateway_id: "gw-production-a",
    gateway_key_id: "gw-production-01",
    issuer_key_id: "issuer-production-01",
    issuer_scope: "production-issuer",
    gateway_seed_source: {:env, "SAFFRON_GATEWAY_SEED"},
    issuer_public_key_hex: String.duplicate("ab", 32),
    version: 1,
    suite_id: 1,
    initial_epoch_ref: 1,
    recovery_allowed: true
  ],
  mesh: [
    enabled: true,
    node_id_ref: 0x11,
    listen_ip: {192, 0, 2, 11},
    listen_port: 41010,
    identity_private_key_source: {:env, "SAFFRON_MESH_IDENTITY_KEY"},
    identity_key_id: "mesh-key-production-01",
    identity_generation: "mesh-generation-01",
    topology_generation: "topology-generation-01",
    allow_owner_exit_fallback: true,
    route_ttl_ms: 30_000,
    ack_timeout_ms: 500,
    retry_budget: 2,
    max_inflight_mesh_chunks: 64,
    max_mesh_payload_bytes: 512,
    duplicate_window_size: 256,
    forwarder_queue_limit: 64,
    peers: []
  ],
  exit: [
    enabled: false,
    max_active_bindings: 128,
    binding_ttl_ms: 15_000,
    max_request_bytes: 16_384,
    max_response_bytes: 65_536,
    max_header_count: 32,
    max_header_bytes: 8_192,
    connect_timeout_ms: 1_000,
    receive_timeout_ms: 5_000,
    pool_timeout_ms: 1_000,
    retry_enabled: false,
    follow_redirects: false,
    allowed_schemes: [:http, :https]
  ],
  simulation: [
    enabled: false
  ]

import_config "#{config_env()}.exs"

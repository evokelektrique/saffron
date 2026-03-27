import Config

config :saffron_server,
  posture: :prototype,
  node: [
    role: :owner_exit,
    name: "prototype-single-node",
    service_id: "saffron-prototype"
  ],
  bootstrap: [
    bootstrap_issuer_id: "saffron-operator-a",
    subject_id: "saffron-prototype",
    record_id: "bootstrap-prototype-single-node",
    strict_bootstrap: false,
    path: nil,
    trusted_signer_id: "saffron-operator-a",
    trusted_key_id: "issuer-01",
    issuer_seed_hex: String.duplicate("10", 32)
  ],
  cluster: [
    enabled: false,
    topologies: []
  ],
  gateway: [
    enabled: true,
    bind_ip: {127, 0, 0, 1},
    port: 53001,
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
    enabled: true,
    node_id_ref: 0x11,
    listen_ip: {127, 0, 0, 1},
    listen_port: 41001,
    identity_private_key_hex: String.duplicate("31", 32),
    identity_key_id: "mesh-key-owner-01",
    identity_generation: "mesh-generation-01",
    topology_generation: "topology-generation-01",
    peers: []
  ],
  exit: [
    enabled: true
  ],
  simulation: [
    enabled: true
  ]

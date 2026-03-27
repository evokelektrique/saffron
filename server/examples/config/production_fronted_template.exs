import Config

config :saffron_server,
  posture: :production,
  node: [
    role: :owner,
    name: "production-owner-a",
    service_id: "production-network"
  ],
  bootstrap: [
    path: "/etc/saffron/bootstrap.json",
    strict_bootstrap: true,
    bootstrap_issuer_id: "production-issuer",
    trusted_signer_id: "production-issuer",
    trusted_key_id: "issuer-production-01"
  ],
  cluster: [
    enabled: false,
    topologies: []
  ],
  gateway: [
    enabled: true,
    bind_ip: {192, 0, 2, 10},
    port: 5300,
    zone: "production.example.test",
    fronting_mode: :dns_fronted,
    fronting_public_udp_port: 53,
    fronting_tcp_capable: true,
    gateway_id: "gw-production-a",
    gateway_key_id: "gw-production-01",
    gateway_seed_source: {:env, "SAFFRON_GATEWAY_SEED"},
    issuer_scope: "production-issuer",
    issuer_key_id: "issuer-production-01",
    issuer_public_key_hex: "REPLACE_WITH_64_HEX_CHARS"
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
    peers: [
      [
        node_id_ref: 0x22,
        role: :forwarder,
        host: {198, 51, 100, 22},
        port: 41020,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-key-forwarder-01",
            generation: "mesh-generation-01",
            public_key_hex: "REPLACE_WITH_FORWARDER_PUBLIC_KEY_HEX"
          ]
        ]
      ],
      [
        node_id_ref: 0x33,
        role: :exit,
        host: {203, 0, 113, 33},
        port: 41030,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-key-exit-01",
            generation: "mesh-generation-01",
            public_key_hex: "REPLACE_WITH_EXIT_PUBLIC_KEY_HEX"
          ]
        ]
      ]
    ]
  ],
  exit: [
    enabled: true
  ],
  simulation: [
    enabled: false
  ]

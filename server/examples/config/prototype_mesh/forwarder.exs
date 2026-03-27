import Config

config :saffron_server,
  posture: :prototype,
  node: [
    role: :forwarder,
    name: "prototype-forwarder",
    service_id: "saffron-prototype"
  ],
  bootstrap: [
    bootstrap_issuer_id: "saffron-operator-a",
    subject_id: "saffron-prototype",
    record_id: "bootstrap-prototype-mesh",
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
    enabled: false,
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
    node_id_ref: 0x22,
    listen_ip: {127, 0, 0, 1},
    listen_port: 41002,
    identity_private_key_hex: String.duplicate("32", 32),
    identity_key_id: "mesh-key-forwarder-01",
    identity_generation: "mesh-generation-01",
    topology_generation: "topology-generation-01",
    peers: [
      [
        node_id_ref: 0x11,
        role: :owner,
        host: {127, 0, 0, 1},
        port: 41001,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-key-owner-01",
            generation: "mesh-generation-01",
            public_key_hex: "04f5f29162c31a8defa18e6e742224ee806fc1718a278be859ba5620402b8f3a"
          ]
        ]
      ],
      [
        node_id_ref: 0x33,
        role: :exit,
        host: {127, 0, 0, 1},
        port: 41003,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-key-exit-01",
            generation: "mesh-generation-01",
            public_key_hex: "7b0d47d93427f8311160781c7c733fd89f88970aef490d8aa0ee19a4cb8a1b14"
          ]
        ]
      ]
    ]
  ],
  exit: [
    enabled: false
  ],
  simulation: [
    enabled: false
  ]

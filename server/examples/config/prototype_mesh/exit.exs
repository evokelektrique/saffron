import Config

config :saffron_server,
  posture: :prototype,
  node: [
    role: :exit,
    name: "prototype-exit",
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
    node_id_ref: 0x33,
    listen_ip: {127, 0, 0, 1},
    listen_port: 41003,
    identity_private_key_hex: String.duplicate("33", 32),
    identity_key_id: "mesh-key-exit-01",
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
        node_id_ref: 0x22,
        role: :forwarder,
        host: {127, 0, 0, 1},
        port: 41002,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          [
            key_id: "mesh-key-forwarder-01",
            generation: "mesh-generation-01",
            public_key_hex: "59d9225473451efffe6b36dbcaefdbf7b1895de62084509a7f5b58bf01d06418"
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

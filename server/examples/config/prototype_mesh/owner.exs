import Config

config :saffron_server,
  posture: :prototype,
  node: [
    role: :owner,
    name: "prototype-owner",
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
    peers: [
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
    enabled: true
  ],
  simulation: [
    enabled: true
  ]

defmodule SaffronServer.Exit.PolicyTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Exit.{EgressRequest, Policy}

  test "production policy rejects loopback literal ips" do
    request = %EgressRequest{
      method: "GET",
      url: "https://127.0.0.1/",
      headers: [],
      body: <<>>,
      scheme: :https,
      host: "127.0.0.1",
      port: 443
    }

    opts = %{
      allowed_schemes: [:https],
      allowed_host_suffixes: ["example.com"],
      allowed_ports: [443],
      allow_literal_ips: false,
      denied_cidrs: [{{127, 0, 0, 0}, 0xFF000000, :inet}]
    }

    assert {:error, :egress_policy_denied, :literal_ip} = Policy.validate_request(request, opts)
  end

  test "production policy rejects hosts outside the allowed suffixes" do
    request = %EgressRequest{
      method: "GET",
      url: "https://blocked.test/",
      headers: [],
      body: <<>>,
      scheme: :https,
      host: "blocked.test",
      port: 443
    }

    opts = %{
      allowed_schemes: [:https],
      allowed_host_suffixes: ["example.com"],
      allowed_ports: [443],
      allow_literal_ips: false,
      denied_cidrs: []
    }

    assert {:error, :egress_policy_denied, :host_suffix} = Policy.validate_request(request, opts)
  end

  test "production policy rejects disallowed ports" do
    request = %EgressRequest{
      method: "GET",
      url: "https://api.example.com:8443/",
      headers: [],
      body: <<>>,
      scheme: :https,
      host: "api.example.com",
      port: 8443
    }

    opts = %{
      allowed_schemes: [:https],
      allowed_host_suffixes: ["example.com"],
      allowed_ports: [443],
      allow_literal_ips: false,
      denied_cidrs: []
    }

    assert {:error, :egress_policy_denied, :port} = Policy.validate_request(request, opts)
  end
end

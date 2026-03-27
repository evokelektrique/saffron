defmodule SaffronServer.Acceptance.LoadSmokeTest do
  use ExUnit.Case, async: false
  @moduletag :load

  alias SaffronServer.Gateway
  alias SaffronServer.Test.IntegrationClient

  test "repeated session establishment and dns exchange stay healthy" do
    for iteration <- 1..5 do
      {:ok, socket} = :gen_udp.open(0, [:binary, active: false])

      try do
        {_context, client_session} = IntegrationClient.establish_session(socket)

        assert :ok =
                 Gateway.enqueue_downlink(client_session.session_ref, %{
                   priority: :interactive,
                   stream_id: 7,
                   payload: "pong-#{iteration}"
                 })

        keepalive = IntegrationClient.build_keepalive_request(client_session, 1, "poll")

        assert {:ok, response_payload} =
                 IntegrationClient.exchange_payload(socket, keepalive, 800 + iteration)

        assert {:ok, envelope} =
                 IntegrationClient.decrypt_response(client_session, 1, response_payload)

        assert envelope.payload.payload_bytes == "pong-#{iteration}"
      after
        :gen_udp.close(socket)
      end
    end

    health = SaffronServer.health_status()

    assert health.liveness == :live
    assert health.readiness == :ready
    assert health.alert_state == :healthy
    assert health.alert_classes == []
    assert health.slo_rollups.session_setup_success_ratio >= 1.0
    assert is_number(health.slo_rollups.dns_exchange_success_ratio)
    assert health.slo_rollups.dns_exchange_error_ratio in [0.0, nil]
  end
end

defmodule SaffronServer.Gateway.SelectionTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Bootstrap
  alias SaffronServer.Gateway.Selection

  setup do
    handler_id = "selection-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler_id,
        [:saffron_server, :bootstrap, :gateway_candidate_state_change],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
    :ok
  end

  test "cooldown gateways are deprioritized" do
    bootstrap = bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"])

    state =
      bootstrap
      |> Selection.new()
      |> Selection.report_failure("gw-a", now_ms: 10)
      |> Selection.report_failure("gw-a", now_ms: 10)

    assert {:ok, candidate} = Selection.select_candidate(state, now_ms: 11)
    assert candidate.gateway_id == "gw-b"
    assert_state_change("gw-a", :candidate, :degraded, :report_failure)
    assert_state_change("gw-a", :degraded, :cooldown, :report_failure)
  end

  test "retired gateways are never selected after bootstrap replacement" do
    state = Selection.new(bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"]))
    replacement = bootstrap_fixture(["gw-b"], ["gw-b"], "bootstrap-select-b")
    state = Selection.apply_bootstrap_to_state(state, replacement, state: :active)

    assert {:ok, candidate} = Selection.select_candidate(state, allow_remote: true)
    assert candidate.gateway_id == "gw-b"
    assert state.candidates["gw-a"].health_state == :retired
    assert_state_change("gw-a", :candidate, :retired, :bootstrap_replaced)
  end

  test "healthy candidates are preferred over candidate candidates" do
    state =
      bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"])
      |> Selection.new()
      |> Selection.report_success("gw-b", now_ms: 12)

    assert {:ok, candidate} = Selection.select_candidate(state, allow_remote: true, now_ms: 13)
    assert candidate.gateway_id == "gw-b"
    assert_state_change("gw-b", :candidate, :healthy, :report_success)
  end

  test "cooldown expiry restores candidates before selection" do
    state =
      bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"])
      |> Selection.new()
      |> Selection.report_failure("gw-a", now_ms: 10)
      |> Selection.report_failure("gw-a", now_ms: 10)

    assert {:ok, candidate} = Selection.select_candidate(state, allow_remote: true, now_ms: 5_011)
    assert candidate.gateway_id == "gw-a"

    assert_state_change("gw-a", :candidate, :degraded, :report_failure)
    assert_state_change("gw-a", :degraded, :cooldown, :report_failure)
    assert_state_change("gw-a", :cooldown, :candidate, :cooldown_elapsed)
  end

  test "stale bootstrap retires all candidates" do
    state =
      bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"])
      |> Selection.new()
      |> Selection.mark_state(:stale)

    assert {:error, :no_gateway_candidate} = Selection.select_candidate(state, allow_remote: true)

    assert Enum.all?(state.candidates, fn {_gateway_id, candidate} ->
             candidate.health_state == :retired
           end)

    assert_state_change("gw-a", :candidate, :retired, :bootstrap_state_retired)
    assert_state_change("gw-b", :candidate, :retired, :bootstrap_state_retired)
  end

  test "revoked bootstrap retires all candidates" do
    state =
      bootstrap_fixture(["gw-a", "gw-b"], ["gw-a", "gw-b"])
      |> Selection.new()
      |> Selection.mark_state(:revoked)

    assert {:error, :no_gateway_candidate} = Selection.select_candidate(state, allow_remote: true)

    assert Enum.all?(state.candidates, fn {_gateway_id, candidate} ->
             candidate.health_state == :retired
           end)

    assert_state_change("gw-a", :candidate, :retired, :bootstrap_state_retired)
    assert_state_change("gw-b", :candidate, :retired, :bootstrap_state_retired)
  end

  defp bootstrap_fixture(gateway_ids, priority_list, record_id \\ "bootstrap-select-a") do
    record = %{
      "envelope" => %{
        "record_version" => 1,
        "record_id" => record_id,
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
        "gateway_list" =>
          Enum.with_index(gateway_ids, 1)
          |> Enum.map(fn {gateway_id, priority_class} ->
            %{
              "gateway_id" => gateway_id,
              "service_id" => "main-network",
              "path_family_set" => ["dns-ingress"],
              "priority_class" => priority_class,
              "validity_hint" => "current"
            }
          end),
        "gateway_priority_list" => priority_list,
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

    Bootstrap.from_source!(record,
      issuer_seed: :binary.copy(<<0x10>>, 32),
      issuer_signer_id: "saffron-operator-a",
      issuer_key_id: "issuer-01",
      now_unix: 1_735_689_601
    )
  end

  defp assert_state_change(gateway_id, from_state, to_state, reason) do
    assert_receive {
      :telemetry_event,
      [:saffron_server, :bootstrap, :gateway_candidate_state_change],
      %{count: 1},
      %{
        gateway_id: ^gateway_id,
        from_state: ^from_state,
        to_state: ^to_state,
        reason: ^reason
      }
    }
  end
end

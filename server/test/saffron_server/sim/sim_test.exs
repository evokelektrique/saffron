defmodule SaffronServer.SimTest do
  use ExUnit.Case, async: false
  @moduletag :sim

  import ExUnit.CaptureIO

  alias SaffronServer.Test.SimAssertions

  test "same seed yields identical summary, metrics, and trace" do
    run_1 =
      SimAssertions.single_run!(
        scenario: :healthy_owner_forwarder_exit,
        profile: :p_steady,
        seed: 42,
        trace: true
      )

    run_2 =
      SimAssertions.single_run!(
        scenario: :healthy_owner_forwarder_exit,
        profile: :p_steady,
        seed: 42,
        trace: true
      )

    assert run_1.summary == run_2.summary
    assert run_1.metrics == run_2.metrics
    assert run_1.trace == run_2.trace
  end

  test "forwarder failure scenario activates owner-exit fallback" do
    run =
      SimAssertions.single_run!(
        scenario: :forwarder_failure_fallback,
        profile: :p_steady,
        seed: 7,
        trace: true
      )

    assert run.summary.fallback_activated == true
    assert run.summary.current_route == :owner_exit
    assert run.summary.route_changes >= 1
  end

  test "budget downgrade scenario emits budget and queue pressure metrics" do
    run =
      SimAssertions.single_run!(
        scenario: :budget_downgrade,
        profile: :p_scarce,
        seed: 9,
        trace: false
      )

    assert run.summary.requests_failed >= 1
    assert SimAssertions.assert_metric(run, "path.budget_class_change")
    assert SimAssertions.assert_metric(run, "stream.queue_drop")
  end

  test "recovery smoke scenarios report success and failure outcomes" do
    success =
      SimAssertions.single_run!(
        scenario: :session_recovery_success,
        profile: :p_steady,
        seed: 5,
        trace: false
      )

    failure =
      SimAssertions.single_run!(
        scenario: :session_recovery_failure,
        profile: :p_steady,
        seed: 5,
        trace: false
      )

    assert success.summary.recovery_outcome == :success
    assert success.summary.gateway_state == :active
    assert failure.summary.recovery_outcome == :failure
    assert failure.summary.run_status == :completed_with_failures
  end

  test "bootstrap expiry retires candidates and blocks later requests" do
    run =
      SimAssertions.single_run!(
        scenario: :bootstrap_expiry,
        profile: :p_steady,
        seed: 13,
        trace: true
      )

    assert SimAssertions.assert_summary(run, :bootstrap_state, :stale)
    assert run.summary.selected_gateway_id == nil
    assert run.summary.current_route == :unavailable
    assert run.summary.requests_failed >= 1
    assert SimAssertions.assert_metric(run, "bootstrap.state_change", %{state: :stale})
    assert SimAssertions.assert_trace(run, "bootstrap_expired")
    assert SimAssertions.assert_trace(run, "route_change", %{route: :unavailable})
  end

  test "bootstrap replacement rotates bootstrap record and selected gateway" do
    run =
      SimAssertions.single_run!(
        scenario: :bootstrap_replacement,
        profile: :p_steady,
        seed: 13,
        trace: true
      )

    assert SimAssertions.assert_summary(run, :bootstrap_record_id, "sim-bootstrap-b")
    assert SimAssertions.assert_summary(run, :bootstrap_state, :active)
    assert run.summary.selected_gateway_id == "gw-c"

    assert SimAssertions.assert_metric(run, "bootstrap.replacement_decision", %{
             action: :activated,
             reason: :scenario_injected,
             activation_eligible: true
           })

    assert SimAssertions.assert_trace(run, "bootstrap_replaced", %{record_id: "sim-bootstrap-b"})
  end

  test "gateway retirement rotates selection through bootstrap replacement" do
    run =
      SimAssertions.single_run!(
        scenario: :gateway_retirement,
        profile: :p_steady,
        seed: 13,
        trace: true
      )

    assert SimAssertions.assert_summary(run, :bootstrap_record_id, "sim-bootstrap-c")
    assert run.summary.selected_gateway_id == "gw-b"
    assert SimAssertions.assert_trace(run, "gateway_retired", %{gateway_id: "gw-a"})

    assert SimAssertions.assert_trace(run, "bootstrap_replaced", %{
             record_id: "sim-bootstrap-c"
           })
  end

  test "forwarder failure and recovery produce route repair and route return" do
    run =
      SimAssertions.single_run!(
        scenario: :forwarder_failure_return,
        profile: :p_steady,
        seed: 17,
        trace: true
      )

    assert run.summary.fallback_activated == true
    assert run.summary.current_route == :owner_forwarder_exit
    assert run.summary.route_changes >= 2

    assert SimAssertions.assert_trace(run, "route_repair", %{
             from: :owner_forwarder_exit,
             route: :owner_exit
           })

    assert SimAssertions.assert_trace(run, "route_return", %{
             route: :owner_forwarder_exit
           })
  end

  test "exit failure and recovery return traffic to the preferred route" do
    run =
      SimAssertions.single_run!(
        scenario: :exit_failure_recovery_return,
        profile: :p_steady,
        seed: 19,
        trace: true
      )

    assert run.summary.current_route == :owner_forwarder_exit
    assert run.summary.requests_failed >= 1
    assert run.summary.requests_succeeded >= 2
    assert run.summary.route_changes >= 2
    assert SimAssertions.assert_trace(run, "route_change", %{route: :unavailable})

    assert SimAssertions.assert_trace(run, "route_return", %{
             from: :unavailable,
             route: :owner_forwarder_exit
           })
  end

  test "mix saffron.sim writes deterministic artifacts" do
    output_dir = Path.join(System.tmp_dir!(), "saffron-sim-#{System.unique_integer([:positive])}")

    capture_io(fn ->
      Mix.Task.reenable("saffron.sim")

      Mix.Tasks.Saffron.Sim.run([
        "--scenario",
        "healthy_owner_exit",
        "--profile",
        "p_steady",
        "--seed",
        "11",
        "--output",
        output_dir,
        "--trace",
        "true"
      ])
    end)

    assert File.exists?(Path.join(output_dir, "summary.json"))
    assert File.exists?(Path.join(output_dir, "metrics.ndjson"))
    assert File.exists?(Path.join(output_dir, "trace.ndjson"))
    assert File.exists?(Path.join(output_dir, "index.json"))
  end
end

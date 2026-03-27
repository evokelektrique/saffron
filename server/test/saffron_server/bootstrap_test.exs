defmodule SaffronServer.BootstrapTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Config
  alias SaffronServer.Bootstrap
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Test.VectorFixture

  setup do
    handler_id = "bootstrap-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler_id,
        [:saffron_server, :bootstrap, :replacement_decision],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
    :ok
  end

  test "default bootstrap policy is signed and round-trips through canonical bytes" do
    runtime = SaffronServer.Config.load!()
    bootstrap = runtime.bootstrap
    bootstrap_uri = Bootstrap.uri(bootstrap)

    assert bootstrap.payload.service_id == runtime.node.service_id
    assert bootstrap_uri == SaffronServer.bootstrap_uri()
    assert String.starts_with?(bootstrap_uri, "saffron://")

    assert Bootstrap.gateway_authorized?(
             bootstrap,
             runtime.gateway.opts.gateway_id,
             runtime.node.service_id
           )

    assert Bootstrap.carrier_allowed?(bootstrap, "dns-encrypted")
    assert Bootstrap.profile_allowed?(bootstrap, :p_steady)
    assert Bootstrap.session_recovery_allowed?(bootstrap)

    assert {:ok, reparsed} =
             Bootstrap.from_source(bootstrap.canonical_bytes,
               trusted_signers: [
                 %{
                   signer_id: bootstrap.envelope.bootstrap_issuer_id,
                   algorithm_id: "ed25519",
                   key_id: runtime.gateway.opts.issuer_key_id,
                   public_key: runtime.gateway.opts.issuer_public_key
                 }
               ],
               require_gateway_id: runtime.gateway.opts.gateway_id,
               require_service_id: runtime.node.service_id,
               require_carrier: "dns-encrypted",
               now_unix: bootstrap.envelope.issued_at + 1
             )

    assert {:ok, uri_reparsed} =
             Bootstrap.from_source(bootstrap_uri,
               trusted_signers: [
                 %{
                   signer_id: bootstrap.envelope.bootstrap_issuer_id,
                   algorithm_id: "ed25519",
                   key_id: runtime.gateway.opts.issuer_key_id,
                   public_key: runtime.gateway.opts.issuer_public_key
                 }
               ],
               require_gateway_id: runtime.gateway.opts.gateway_id,
               require_service_id: runtime.node.service_id,
               require_carrier: "dns-encrypted",
               now_unix: bootstrap.envelope.issued_at + 1
             )

    assert reparsed.canonical_bytes == bootstrap.canonical_bytes
    assert uri_reparsed.canonical_bytes == bootstrap.canonical_bytes
  end

  test "bootstrap rejects unauthorized gateway selection" do
    runtime = SaffronServer.Config.load!()

    assert {:error, :bootstrap_gateway_not_authorized} =
             Bootstrap.validate(runtime.bootstrap,
               trusted_signers: [
                 %{
                   signer_id: runtime.bootstrap.envelope.bootstrap_issuer_id,
                   algorithm_id: "ed25519",
                   key_id: runtime.gateway.opts.issuer_key_id,
                   public_key: runtime.gateway.opts.issuer_public_key
                 }
               ],
               require_gateway_id: "gw-z",
               require_service_id: runtime.node.service_id,
               require_carrier: "dns-encrypted",
               now_unix: runtime.bootstrap.envelope.issued_at + 1
             )
  end

  test "bootstrap replacement decisions are emitted for stage, activate, and revoke" do
    original_bootstrap = Config.current().bootstrap

    on_exit(fn ->
      assert {:ok, _runtime} =
               SaffronServer.reload_bootstrap(canonical_json: original_bootstrap.canonical_bytes)
    end)

    candidate_record =
      original_bootstrap.canonical_bytes
      |> Jason.decode!()
      |> put_in(["envelope", "record_id"], "bootstrap-stage-activate-01")
      |> put_in(["envelope", "issued_at"], original_bootstrap.envelope.issued_at + 60)
      |> put_in(["envelope", "not_before"], original_bootstrap.envelope.issued_at + 60)
      |> put_in(["envelope", "not_after"], original_bootstrap.envelope.not_after + 60)
      |> strip_signature_values()

    assert {:ok, %{record_id: "bootstrap-stage-activate-01", activation_eligible?: true}} =
             SaffronServer.stage_bootstrap(record: candidate_record)

    assert_replacement_decision(:staged, :eligible, true)

    assert %{bootstrap_candidates: candidates} = SaffronServer.bootstrap_status()
    assert Enum.any?(candidates, &(&1.record_id == "bootstrap-stage-activate-01"))

    assert {:ok, runtime} = SaffronServer.activate_bootstrap("bootstrap-stage-activate-01")
    assert runtime.bootstrap.envelope.record_id == "bootstrap-stage-activate-01"

    assert_replacement_decision(:activated, :operator_requested, false)

    assert {:ok, %{bootstrap_state: :revoked}} =
             SaffronServer.revoke_bootstrap(record_id: "bootstrap-stage-activate-01")

    assert_replacement_decision(:revoked, :not_applicable, false)
  end

  test "revoked authorization handle is rejected during establishment" do
    context = %{
      VectorFixture.av101_context()
      | authorization_object: %{
          VectorFixture.av101_context().authorization_object
          | revocation_handle: "rev-unit-0001"
        }
    }

    derived = Establishment.derive(context)
    assert {:ok, _status} = SaffronServer.revoke_authorization_handle("rev-unit-0001")

    assert {:error, :authorization_revoked} =
             Establishment.start_server(server_config_fixture(), derived.client_hello)
  end

  test "server establishment config rejects authorization objects with the wrong issuer key id" do
    derived = Establishment.derive(VectorFixture.av101_context())

    {:ok, client_hello} = Establishment.parse_client_hello(derived.client_hello)

    bad_client_hello =
      %{
        client_hello
        | authorization_object: %{client_hello.authorization_object | issuer_key_id: "issuer-99"}
      }
      |> then(fn modified ->
        SaffronServer.Core.Binary.u8(modified.version) <>
          SaffronServer.Core.Binary.u16(modified.suite_id) <>
          modified.client_ephemeral_public_key <>
          SaffronServer.Core.Binary.u8(modified.authorization_encoding_type) <>
          SaffronServer.Core.Binary.lp(
            SaffronServer.Core.Authentication.AuthorizationObject.canonical_bytes(
              modified.authorization_object
            )
          ) <>
          modified.transcript_nonce
      end)

    assert {:error, :issuer_key_mismatch} =
             Establishment.start_server(server_config_fixture(), bad_client_hello)
  end

  test "server establishment config rejects gateway trust binding mismatch for gateway identity" do
    derived = Establishment.derive(VectorFixture.av101_context())

    assert {:error, :gateway_identity_mismatch} =
             Establishment.start_server(
               server_config_fixture(%{gateway_id: "gw-z"}),
               derived.client_hello
             )
  end

  test "server establishment config rejects gateway trust binding mismatch for issuer scope" do
    derived = Establishment.derive(VectorFixture.av101_context())

    assert {:error, :issuer_scope_mismatch} =
             Establishment.start_server(
               server_config_fixture(%{issuer_scope: "saffron-operator-z"}),
               derived.client_hello
             )
  end

  test "server establishment config rejects gateway trust binding mismatch for service identity" do
    derived = Establishment.derive(VectorFixture.av101_context())

    assert {:error, :service_mismatch} =
             Establishment.start_server(
               server_config_fixture(%{service_id: "other-network"}),
               derived.client_hello
             )
  end

  defp server_config_fixture(overrides \\ %{}) do
    runtime = Config.load!()
    gateway_id = Map.fetch!(runtime.gateway.opts, :gateway_id)
    issuer_key_id = Map.fetch!(runtime.gateway.opts, :issuer_key_id)
    issuer_scope = Map.fetch!(runtime.gateway.opts, :issuer_scope)

    {:ok, gateway_record} =
      Bootstrap.gateway_record(runtime.bootstrap, gateway_id, runtime.node.service_id)

    trust_binding = %Establishment.TrustBinding{
      gateway_id: gateway_id,
      service_id: runtime.node.service_id,
      issuer_scope: Bootstrap.issuer_scope(runtime.bootstrap),
      issuer_key_id: issuer_key_id,
      issuer_public_key: Map.fetch!(runtime.gateway.opts, :issuer_public_key),
      bootstrap_record_id: Bootstrap.record_id(runtime.bootstrap),
      bootstrap_subject_id: Bootstrap.subject_id(runtime.bootstrap),
      gateway_record: gateway_record
    }

    base = %Establishment.ServerConfig{
      version: 1,
      suite_id: 1,
      gateway_id: gateway_id,
      gateway_key_id: "gw-01",
      gateway_seed: :binary.copy(<<0x12>>, 32),
      issuer_scope: issuer_scope,
      issuer_key_id: issuer_key_id,
      issuer_public_key: Map.fetch!(runtime.gateway.opts, :issuer_public_key),
      service_id: runtime.node.service_id,
      trust_binding: trust_binding,
      initial_epoch_ref: 1,
      recovery_allowed: true
    }

    struct!(base, overrides)
  end

  defp strip_signature_values(%{"signatures" => signatures} = record) do
    Map.put(
      record,
      "signatures",
      Enum.map(signatures, &Map.drop(&1, ["signature_value", "signature_value_hex"]))
    )
  end

  defp assert_replacement_decision(action, reason, activation_eligible) do
    assert_receive {
      :telemetry_event,
      [:saffron_server, :bootstrap, :replacement_decision],
      %{count: 1},
      %{
        action: ^action,
        reason: ^reason,
        activation_eligible: ^activation_eligible
      }
    }
  end
end

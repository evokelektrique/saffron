ExUnit.start()

defmodule SaffronServer.Test.VectorFixture do
  @moduledoc false

  alias SaffronServer.Core.Authentication.{AuthorizationObject, Establishment}

  def hex!(value), do: Base.decode16!(String.upcase(value), case: :mixed)

  def av101_context do
    %Establishment.Context{
      version: 1,
      suite_id: 1,
      client_key_id: "client-01",
      gateway_key_id: "gw-01",
      issuer_seed: :binary.copy(<<0x10>>, 32),
      client_seed: :binary.copy(<<0x11>>, 32),
      gateway_seed: :binary.copy(<<0x12>>, 32),
      client_ephemeral_private_key: :binary.copy(<<0x21>>, 32),
      gateway_ephemeral_private_key: :binary.copy(<<0x22>>, 32),
      authorization_object: %AuthorizationObject{
        authorization_id: "auth-0001",
        service_id: "main-network",
        client_public_key: <<>>,
        issuer_key_id: "issuer-01",
        not_before: 1_774_310_400,
        not_after: 1_776_902_400,
        access_class: 0,
        feature_flags: 0,
        revocation_handle: "rev-0001"
      },
      transcript_nonce: :binary.copy(<<0x55>>, 16),
      initial_epoch_ref: 1,
      recovery_allowed: true
    }
  end
end

Application.ensure_all_started(:saffron_server)

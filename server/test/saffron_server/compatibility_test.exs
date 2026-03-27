defmodule SaffronServer.CompatibilityTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Core.{Authentication.Establishment, Envelope, MeshChunk}
  alias SaffronServer.Test.VectorFixture

  test "unsupported envelope version fails closed" do
    packet = <<2, 1, 0::16, 1::32, 1::16, 1::64>>
    assert {:error, :unsupported_version} = Envelope.decode_visible(packet)
  end

  test "unsupported mesh chunk version fails closed" do
    packet = <<2, 0, 1::64, 1::64, 0, 1, 0::16>>
    assert {:error, :unsupported_mesh_version} = MeshChunk.decode_header(packet)
  end

  test "mismatched gateway hello version and suite are rejected" do
    context = VectorFixture.av101_context()
    derived = Establishment.derive(context)

    <<_version, rest::binary>> = derived.gateway_hello
    wrong_version = <<2, rest::binary>>
    assert {:error, :version_mismatch} = Establishment.build_client_finish(context, wrong_version)

    <<version::8, _suite::16, rest::binary>> = derived.gateway_hello
    wrong_suite = <<version, 2::16, rest::binary>>
    assert {:error, :suite_mismatch} = Establishment.build_client_finish(context, wrong_suite)
  end
end

defmodule SaffronServer.Mesh.OwnerSink do
  @moduledoc """
  Owner-side upload sink that hands completed gateway uploads into the mesh route manager.
  """

  @spec deliver(non_neg_integer(), non_neg_integer(), binary(), map()) :: :ok | {:error, atom()}
  def deliver(session_ref, stream_id, payload, metadata \\ %{}) do
    SaffronServer.Mesh.submit_owner_payload(session_ref, stream_id, payload, metadata)
  end
end

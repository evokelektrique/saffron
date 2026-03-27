defmodule SaffronServer.Gateway.UploadSink.Noop do
  @moduledoc """
  Temporary upload sink used until mesh and exit handoff exists.
  """

  @spec deliver(non_neg_integer(), non_neg_integer(), binary(), map()) :: :ok
  def deliver(_session_ref, _stream_id, _payload, _metadata \\ %{}) do
    :ok
  end
end

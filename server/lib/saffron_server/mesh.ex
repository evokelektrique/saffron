defmodule SaffronServer.Mesh do
  @moduledoc """
  Public mesh facade for owner submission and mesh runtime status.
  """

  alias SaffronServer.Mesh.{Coordinator, RouteManager}

  @spec status() :: map()
  def status do
    Coordinator.status()
  end

  @spec submit_owner_payload(non_neg_integer(), non_neg_integer(), binary(), map()) ::
          :ok | {:error, atom()}
  def submit_owner_payload(session_ref, stream_id, payload, metadata \\ %{})
      when is_integer(session_ref) and session_ref >= 0 and is_integer(stream_id) and
             stream_id >= 0 and
             is_binary(payload) and is_map(metadata) do
    RouteManager.submit_owner_payload(session_ref, stream_id, payload, metadata)
  end

  @spec route_status(non_neg_integer()) :: map() | nil
  def route_status(session_ref) when is_integer(session_ref) and session_ref >= 0 do
    RouteManager.route_status(session_ref)
  end
end

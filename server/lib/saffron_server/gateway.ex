defmodule SaffronServer.Gateway do
  @moduledoc """
  Public owner-gateway facade for DNS ingress status and session access.
  """

  alias SaffronServer.Gateway.{Coordinator, DnsListener, Selection}

  @spec status() :: map()
  def status do
    Coordinator.status()
  end

  @spec listener_port() :: non_neg_integer()
  def listener_port do
    DnsListener.port()
  end

  @spec lookup_session(non_neg_integer()) :: pid() | nil
  def lookup_session(session_ref) when is_integer(session_ref) and session_ref >= 0 do
    Coordinator.lookup_session(session_ref)
  end

  @spec enqueue_downlink(non_neg_integer(), map() | struct()) :: :ok | {:error, atom()}
  def enqueue_downlink(session_ref, item) when is_integer(session_ref) and session_ref >= 0 do
    Coordinator.enqueue_downlink(session_ref, item)
  end

  @spec selection_status() :: map()
  def selection_status do
    Selection.status()
  end
end

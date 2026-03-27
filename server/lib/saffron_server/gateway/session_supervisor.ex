defmodule SaffronServer.Gateway.SessionSupervisor do
  @moduledoc """
  Dynamic supervisor for owner-side session processes.
  """

  use DynamicSupervisor

  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.Authentication.Establishment

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    DynamicSupervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec start_session(Establishment.ServerResult.t(), Profile.t(), module()) ::
          DynamicSupervisor.on_start_child()
  def start_session(%Establishment.ServerResult{} = result, %Profile{} = profile, upload_sink) do
    spec =
      {SaffronServer.Gateway.Session,
       session_result: result, profile: profile, upload_sink: upload_sink}

    DynamicSupervisor.start_child(__MODULE__, spec)
  end

  @spec can_start_more?(pos_integer()) :: boolean()
  def can_start_more?(limit) when is_integer(limit) and limit > 0 do
    %{active: active} = DynamicSupervisor.count_children(__MODULE__)
    active < limit
  end

  @spec status() :: map()
  def status do
    DynamicSupervisor.count_children(__MODULE__)
  end

  @spec mark_all_non_renewable(atom()) :: :ok
  def mark_all_non_renewable(reason) when is_atom(reason) do
    mark_matching_non_renewable(:all, reason)
  end

  @spec mark_matching_non_renewable(:all | tuple(), atom()) :: :ok
  def mark_matching_non_renewable(match, reason) when is_atom(reason) do
    case Process.whereis(__MODULE__) do
      pid when is_pid(pid) ->
        pid
        |> DynamicSupervisor.which_children()
        |> Enum.each(fn
          {_id, child_pid, :worker, [SaffronServer.Gateway.Session]} when is_pid(child_pid) ->
            case match do
              :all ->
                SaffronServer.Gateway.Session.mark_non_renewable(child_pid, reason)

              matcher ->
                GenServer.cast(child_pid, {:mark_non_renewable_if, matcher, reason})
            end

          _ ->
            :ok
        end)

      _ ->
        :ok
    end

    :ok
  end

  @impl true
  def init(_opts) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end
end

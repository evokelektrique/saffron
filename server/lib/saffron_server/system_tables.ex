defmodule SaffronServer.SystemTables do
  @moduledoc """
  Owns the ETS tables reserved for bounded shared lookup.
  """

  use GenServer

  @session_index :saffron_server_session_index
  @route_index :saffron_server_route_index
  @replay_index :saffron_server_replay_index
  @pending_auth_index :saffron_server_pending_auth_index

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec session_index() :: atom()
  def session_index, do: @session_index

  @spec route_index() :: atom()
  def route_index, do: @route_index

  @spec replay_index() :: atom()
  def replay_index, do: @replay_index

  @spec pending_auth_index() :: atom()
  def pending_auth_index, do: @pending_auth_index

  @spec table_names() :: [atom()]
  def table_names do
    [@session_index, @route_index, @replay_index, @pending_auth_index]
  end

  @impl true
  def init(_opts) do
    Enum.each(table_names(), fn table_name ->
      :ets.new(table_name, [
        :named_table,
        :public,
        read_concurrency: true,
        write_concurrency: true
      ])
    end)

    {:ok, %{tables: table_names()}}
  end
end

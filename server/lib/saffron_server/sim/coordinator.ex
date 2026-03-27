defmodule SaffronServer.Sim.Coordinator do
  @moduledoc """
  Thin coordinator for the deterministic simulation harness.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Sim

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec run(keyword()) :: map()
  def run(opts \\ []) do
    GenServer.call(__MODULE__, {:run, opts}, :infinity)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @impl true
  def init(%Service{} = service) do
    {:ok,
     %{
       service: service,
       phase: :simulation_harness,
       started_at_ms: System.monotonic_time(:millisecond),
       last_run_summary: nil
     }}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply,
     %{
       phase: state.phase,
       scenarios: Sim.scenario_names(),
       last_run_summary: state.last_run_summary
     }, state}
  end

  def handle_call({:run, opts}, _from, state) do
    result = Sim.run(opts)
    last_run_summary = result.runs |> List.last() |> then(fn run -> run && run.summary end)
    {:reply, result, %{state | last_run_summary: last_run_summary}}
  end
end

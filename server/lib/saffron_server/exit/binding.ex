defmodule SaffronServer.Exit.Binding do
  @moduledoc """
  Bounded exit-side request binding keyed by `{route_id, mesh_fragment_id}`.

  Bindings own request reassembly, outbound HTTP task tracking, and reverse-path
  response slicing for one logical request. They do not own client
  authentication or route-selection authority.
  """

  alias SaffronServer.Mesh.RouteContext

  @enforce_keys [:key, :route, :stream_id, :mesh_fragment_id, :phase, :created_at_ms, :timer_ref]
  defstruct [
    :key,
    :route,
    :stream_id,
    :mesh_fragment_id,
    :phase,
    :created_at_ms,
    :timer_ref,
    :scheme,
    :url,
    task: nil
  ]

  @type phase :: :receiving | :requesting | :responding | :completed

  @type t :: %__MODULE__{
          key: {non_neg_integer(), non_neg_integer()},
          route: RouteContext.t(),
          stream_id: non_neg_integer(),
          mesh_fragment_id: non_neg_integer(),
          phase: phase(),
          created_at_ms: integer(),
          timer_ref: reference(),
          scheme: atom() | nil,
          url: binary() | nil,
          task: Task.t() | nil
        }
end

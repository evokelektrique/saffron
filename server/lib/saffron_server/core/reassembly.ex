defmodule SaffronServer.Core.Reassembly do
  @moduledoc """
  Bounded fragment reassembly helper with priority-aware overflow handling.
  """

  @priority_score %{background: 1, interactive: 2, control: 3}

  defmodule Group do
    @moduledoc """
    One in-progress fragment group tracked by the bounded reassembly helper.
    """

    @enforce_keys [:stream_id, :fragment_id, :priority, :fragments, :bytes_reserved]
    defstruct [:stream_id, :fragment_id, :priority, :fragments, :bytes_reserved, :final_length]

    @type t :: %__MODULE__{
            stream_id: non_neg_integer(),
            fragment_id: non_neg_integer(),
            priority: :control | :interactive | :background,
            fragments: %{non_neg_integer() => binary()},
            bytes_reserved: non_neg_integer(),
            final_length: non_neg_integer() | nil
          }
  end

  @enforce_keys [:max_groups, :max_bytes]
  defstruct [:max_groups, :max_bytes, groups: %{}, total_bytes: 0]

  @type t :: %__MODULE__{
          max_groups: pos_integer(),
          max_bytes: pos_integer(),
          groups: %{tuple() => Group.t()},
          total_bytes: non_neg_integer()
        }

  @type insert_result ::
          {:ok, t(), {:incomplete, Group.t()}}
          | {:ok, t(), {:complete, binary()}}
          | {:error, :reassembly_budget_exceeded}

  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    %__MODULE__{
      max_groups: Keyword.get(opts, :max_groups, 32),
      max_bytes: Keyword.get(opts, :max_bytes, 256 * 1024)
    }
  end

  @spec insert(
          t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          binary(),
          non_neg_integer() | nil,
          atom()
        ) ::
          insert_result()
  def insert(%__MODULE__{} = state, stream_id, fragment_id, offset, bytes, final_length, priority)
      when is_integer(stream_id) and is_integer(fragment_id) and is_integer(offset) and
             offset >= 0 and
             is_binary(bytes) and priority in [:control, :interactive, :background] do
    key = {stream_id, fragment_id}

    %Group{} =
      group =
      Map.get(state.groups, key, %Group{
        stream_id: stream_id,
        fragment_id: fragment_id,
        priority: priority,
        fragments: %{},
        bytes_reserved: 0,
        final_length: final_length
      })

    existing_bytes = Map.get(group.fragments, offset)
    byte_delta = byte_size(bytes) - if(existing_bytes, do: byte_size(existing_bytes), else: 0)

    with {:ok, %__MODULE__{} = state} <- ensure_capacity(state, byte_delta, key, priority),
         group <- %Group{
           group
           | fragments: Map.put(group.fragments, offset, bytes),
             bytes_reserved: group.bytes_reserved + byte_delta,
             final_length: final_length || group.final_length
         } do
      groups = Map.put(state.groups, key, group)
      state = %__MODULE__{state | groups: groups, total_bytes: state.total_bytes + byte_delta}

      case assemble(group) do
        {:complete, payload} ->
          cleaned_state = remove_group(state, key)
          {:ok, cleaned_state, {:complete, payload}}

        :incomplete ->
          {:ok, state, {:incomplete, group}}
      end
    end
  end

  defp ensure_capacity(state, byte_delta, key, priority) do
    projected_groups =
      if(Map.has_key?(state.groups, key),
        do: map_size(state.groups),
        else: map_size(state.groups) + 1
      )

    projected_bytes = state.total_bytes + byte_delta

    cond do
      projected_groups <= state.max_groups and projected_bytes <= state.max_bytes ->
        {:ok, state}

      true ->
        maybe_drop_lower_priority(state, byte_delta, key, priority)
    end
  end

  defp maybe_drop_lower_priority(state, byte_delta, key, priority) do
    case lowest_priority_key(state.groups, priority) do
      nil ->
        {:error, :reassembly_budget_exceeded}

      eviction_key ->
        state = remove_group(state, eviction_key)
        ensure_capacity(state, byte_delta, key, priority)
    end
  end

  defp lowest_priority_key(groups, incoming_priority) do
    incoming_score = Map.fetch!(@priority_score, incoming_priority)

    groups
    |> Enum.filter(fn {_key, group} ->
      Map.fetch!(@priority_score, group.priority) < incoming_score
    end)
    |> Enum.min_by(fn {_key, group} -> Map.fetch!(@priority_score, group.priority) end, fn ->
      nil
    end)
    |> case do
      nil -> nil
      {key, _group} -> key
    end
  end

  defp assemble(%Group{final_length: nil}), do: :incomplete

  defp assemble(%Group{fragments: fragments, final_length: final_length}) do
    {payload, cursor} =
      fragments
      |> Enum.sort_by(fn {offset, _bytes} -> offset end)
      |> Enum.reduce_while({<<>>, 0}, fn {offset, bytes}, {acc, cursor} ->
        cond do
          offset != cursor ->
            {:halt, {acc, :gap}}

          true ->
            {:cont, {acc <> bytes, cursor + byte_size(bytes)}}
        end
      end)

    if cursor == final_length do
      {:complete, payload}
    else
      :incomplete
    end
  end

  defp remove_group(state, key) do
    case Map.pop(state.groups, key) do
      {nil, _groups} ->
        state

      {group, groups} ->
        %__MODULE__{} = state
        %{state | groups: groups, total_bytes: state.total_bytes - group.bytes_reserved}
    end
  end
end

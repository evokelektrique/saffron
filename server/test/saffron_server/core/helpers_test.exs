defmodule SaffronServer.Core.HelpersTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Core.{
    AckRange,
    AckRangeSet,
    FragmentBudget,
    ReplayWindow,
    Reassembly
  }

  alias SaffronServer.Core.StateMachine.Gateway

  test "ack ranges reject overlap and non-sparse adjacency" do
    assert {:error, :overlapping_ranges} =
             AckRangeSet.new(0, [
               %AckRange{range_start_delta: 2, range_length: 3},
               %AckRange{range_start_delta: 4, range_length: 2}
             ])

    assert {:error, :non_sparse_ranges} =
             AckRangeSet.new(0, [
               %AckRange{range_start_delta: 1, range_length: 2},
               %AckRange{range_start_delta: 3, range_length: 2}
             ])
  end

  test "ack ranges decode compact payloads" do
    encoded = <<0::32, 1::16, 4::32, 2::16, 0xAA, 0xBB>>
    assert {:ok, ranges, <<0xAA, 0xBB>>} = AckRangeSet.decode_compact(2, encoded)

    assert ranges == [
             %AckRange{range_start_delta: 0, range_length: 1},
             %AckRange{range_start_delta: 4, range_length: 2}
           ]
  end

  test "acknowledged_sequences merges highest contiguous and sparse ranges" do
    assert {:ok, acknowledged} =
             AckRangeSet.acknowledged_sequences(2, [
               %AckRange{range_start_delta: 5, range_length: 2}
             ])

    assert MapSet.equal?(acknowledged, MapSet.new([1, 2, 5, 6]))
  end

  test "replay window distinguishes new duplicate and too_old sequences" do
    window = ReplayWindow.new(4)
    assert ReplayWindow.eligible?(window, 10) == :new
    assert {:ok, window} = ReplayWindow.accept(window, 10)
    assert ReplayWindow.eligible?(window, 10) == :duplicate
    assert {:ok, window} = ReplayWindow.accept(window, 13)
    assert ReplayWindow.eligible?(window, 8) == :too_old
  end

  test "fragment budget downgrades and selects smaller fragments under pressure" do
    usable = FragmentBudget.conservative_payload_budget(1500, 200, 50, 16, 100)
    assert usable == 1134
    assert FragmentBudget.downgrade(:b3) == :b2
    assert FragmentBudget.choose_fragment_budget(:b3, :scarce, :high, true, usable) < 300
    assert FragmentBudget.choose_fragment_budget(:b4, :opportunistic, :low, false, usable) == 1134
  end

  test "reassembly completes contiguous fragments" do
    state = Reassembly.new(max_groups: 2, max_bytes: 32)

    assert {:ok, state, {:incomplete, _group}} =
             Reassembly.insert(state, 7, 1001, 0, "he", 5, :interactive)

    assert {:ok, state, {:complete, "hello"}} =
             Reassembly.insert(state, 7, 1001, 2, "llo", 5, :interactive)

    assert state.total_bytes == 0
  end

  test "reassembly preserves higher priority by evicting lower priority groups" do
    state = Reassembly.new(max_groups: 2, max_bytes: 10)
    {:ok, state, {:incomplete, _}} = Reassembly.insert(state, 1, 1, 0, "aaaa", nil, :background)
    {:ok, state, {:incomplete, _}} = Reassembly.insert(state, 2, 2, 0, "bbbb", nil, :background)

    assert {:ok, state, {:incomplete, _}} =
             Reassembly.insert(state, 3, 3, 0, "cccc", nil, :control)

    assert map_size(state.groups) == 2
    refute Map.has_key?(state.groups, {1, 1}) and Map.has_key?(state.groups, {2, 2})
  end

  test "gateway state machine follows documented transitions" do
    assert {:ok, %{to: :pending_auth}} =
             Gateway.transition(:unknown, :candidate_establishment_message, %{
               auth_context_parsable?: true
             })

    assert {:ok, %{to: :active}} =
             Gateway.transition(:pending_auth, :auth_success, %{policy_allows?: true})

    assert {:ok, %{to: :degraded}} =
             Gateway.transition(:active, :repeated_path_starvation, %{})

    assert {:ok, %{to: :active}} =
             Gateway.transition(:degraded, :healthy_request_opportunities_return, %{})

    assert {:error, :invalid_transition} =
             Gateway.transition(:unknown, :auth_success, %{policy_allows?: true})
  end
end

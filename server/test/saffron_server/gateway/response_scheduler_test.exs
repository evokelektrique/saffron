defmodule SaffronServer.Gateway.ResponseSchedulerTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.{AckRange, Reassembly, ReplayWindow}
  alias SaffronServer.Gateway.{DownlinkItem, ResponseScheduler, SessionState}

  test "preserves control then ack then interactive then foreground then background order" do
    state =
      %SessionState{
        session_ref: 1,
        epoch_ref: 1,
        gateway_state: :active,
        mode: :steady,
        profile: Profile.preset!(:p_steady),
        established_at_ms: 0,
        send_sequence: 1,
        replay_window: ReplayWindow.new(),
        reassembly: Reassembly.new(),
        traffic_secret_c2g: :binary.copy(<<1>>, 32),
        traffic_secret_g2c: :binary.copy(<<2>>, 32),
        mesh_traffic_secret: :binary.copy(<<5>>, 32),
        mesh_nonce_base: :binary.copy(<<6>>, 12),
        nonce_base_c2g: :binary.copy(<<3>>, 12),
        nonce_base_g2c: :binary.copy(<<4>>, 12),
        upload_sink: SaffronServer.Gateway.UploadSink.Noop,
        pending_ack_ranges: [%AckRange{range_start_delta: 7, range_length: 1}],
        control_queue: [%DownlinkItem{priority: :control, message_class: :control, payload: "c"}],
        interactive_queue: [
          %DownlinkItem{priority: :interactive, message_class: :data, payload: "i"}
        ],
        foreground_queue: [
          %DownlinkItem{priority: :foreground, message_class: :data, payload: "f"}
        ],
        background_queue: [
          %DownlinkItem{priority: :background, message_class: :data, payload: "b"}
        ],
        queue_bytes: %{control: 1, interactive: 1, foreground: 1, background: 1}
      }

    assert {:item, %DownlinkItem{priority: :control}, state} =
             ResponseScheduler.next_response(state)

    assert {:ack, [_], state} = ResponseScheduler.next_response(state)

    assert {:item, %DownlinkItem{priority: :interactive}, state} =
             ResponseScheduler.next_response(state)

    assert {:item, %DownlinkItem{priority: :foreground}, state} =
             ResponseScheduler.next_response(state)

    assert {:item, %DownlinkItem{priority: :background}, _state} =
             ResponseScheduler.next_response(state)
  end
end

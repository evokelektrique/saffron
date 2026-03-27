defmodule SaffronServer.Core.StateMachine.Gateway do
  @moduledoc """
  Pure gateway-side session transition helper.
  """

  @type state :: :unknown | :pending_auth | :active | :degraded | :closing | :expired

  @type event ::
          :candidate_establishment_message
          | :unauthenticated_non_establishment_message
          | :auth_success
          | :auth_failure
          | :auth_timeout
          | :valid_authenticated_message
          | :repeated_path_starvation
          | :close_request
          | :credential_expiry
          | :healthy_request_opportunities_return
          | :session_recovery_request
          | :expiry_or_policy_close
          | :queues_drained
          | :close_timeout
          | :message_for_old_session

  @spec transition(state(), event(), map()) ::
          {:ok, %{from: state(), to: state(), actions: [atom()]}} | {:error, :invalid_transition}
  def transition(:unknown, :candidate_establishment_message, %{auth_context_parsable?: true}) do
    {:ok, %{from: :unknown, to: :pending_auth, actions: [:allocate_pending_auth_context]}}
  end

  def transition(:unknown, :unauthenticated_non_establishment_message, _meta) do
    {:ok, %{from: :unknown, to: :unknown, actions: [:low_information_reject]}}
  end

  def transition(:pending_auth, :auth_success, %{policy_allows?: true}) do
    {:ok,
     %{
       from: :pending_auth,
       to: :active,
       actions: [:allocate_session, :allocate_queues, :allocate_replay_window]
     }}
  end

  def transition(:pending_auth, :auth_failure, _meta) do
    {:ok,
     %{
       from: :pending_auth,
       to: :unknown,
       actions: [:clear_pending_context, :low_information_reject]
     }}
  end

  def transition(:pending_auth, :auth_timeout, _meta) do
    {:ok, %{from: :pending_auth, to: :unknown, actions: [:clear_pending_context]}}
  end

  def transition(:active, :valid_authenticated_message, _meta) do
    {:ok,
     %{
       from: :active,
       to: :active,
       actions: [:update_ack_state, :update_queues, :update_policy_counters]
     }}
  end

  def transition(:active, :repeated_path_starvation, _meta) do
    {:ok, %{from: :active, to: :degraded, actions: [:shed_background_work]}}
  end

  def transition(:active, :close_request, _meta) do
    {:ok, %{from: :active, to: :closing, actions: [:mark_session_draining]}}
  end

  def transition(:active, :credential_expiry, _meta) do
    {:ok, %{from: :active, to: :closing, actions: [:stop_accepting_new_streams]}}
  end

  def transition(:degraded, :healthy_request_opportunities_return, _meta) do
    {:ok, %{from: :degraded, to: :active, actions: [:restore_normal_scheduling]}}
  end

  def transition(:degraded, :session_recovery_request, %{session_recovery_permitted?: true}) do
    {:ok, %{from: :degraded, to: :active, actions: [:validate_bounded_session_recovery_context]}}
  end

  def transition(:degraded, :expiry_or_policy_close, _meta) do
    {:ok, %{from: :degraded, to: :closing, actions: [:enter_draining_close]}}
  end

  def transition(:closing, :queues_drained, _meta) do
    {:ok, %{from: :closing, to: :expired, actions: [:delete_session]}}
  end

  def transition(:closing, :close_timeout, _meta) do
    {:ok,
     %{from: :closing, to: :expired, actions: [:force_clear_egress_bindings, :force_clear_queues]}}
  end

  def transition(:expired, :message_for_old_session, _meta) do
    {:ok, %{from: :expired, to: :expired, actions: [:low_information_reject]}}
  end

  def transition(_state, _event, _meta), do: {:error, :invalid_transition}
end

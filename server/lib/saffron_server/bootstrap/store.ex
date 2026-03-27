defmodule SaffronServer.Bootstrap.Store do
  @moduledoc """
  Bounded in-memory bootstrap inventory owned by the config provider.
  """

  alias SaffronServer.Bootstrap
  alias SaffronServer.Bootstrap.Revocation

  defmodule Entry do
    @moduledoc false

    @enforce_keys [:record_id, :subject_id, :service_id, :bootstrap, :state]
    defstruct [
      :record_id,
      :subject_id,
      :service_id,
      :bootstrap,
      :state,
      :inserted_at_ms,
      activation_eligible?: false,
      activation_reason: :stored
    ]

    @type state :: :active | :candidate | :superseded | :revoked

    @type t :: %__MODULE__{
            record_id: String.t(),
            subject_id: String.t(),
            service_id: String.t(),
            bootstrap: Bootstrap.t(),
            state: state(),
            inserted_at_ms: integer(),
            activation_eligible?: boolean(),
            activation_reason: atom()
          }
  end

  @enforce_keys [:active_record_id, :entries, :revocations]
  defstruct [:active_record_id, :entries, :revocations, :last_decision]

  @type t :: %__MODULE__{
          active_record_id: String.t(),
          entries: %{String.t() => Entry.t()},
          revocations: %{String.t() => Revocation.t()},
          last_decision: map() | nil
        }

  @spec new(Bootstrap.t()) :: t()
  def new(%Bootstrap{} = bootstrap) do
    record_id = Bootstrap.record_id(bootstrap)

    %__MODULE__{
      active_record_id: record_id,
      entries: %{
        record_id =>
          entry_for(bootstrap, :active,
            activation_eligible?: false,
            activation_reason: :active_record
          )
      },
      revocations: %{},
      last_decision: nil
    }
  end

  @spec active_entry(t()) :: Entry.t()
  def active_entry(%__MODULE__{active_record_id: record_id, entries: entries}) do
    Map.fetch!(entries, record_id)
  end

  @spec entries(t()) :: %{String.t() => Entry.t()}
  def entries(%__MODULE__{entries: entries}), do: entries

  @spec last_decision(t()) :: map() | nil
  def last_decision(%__MODULE__{last_decision: last_decision}), do: last_decision

  @spec revocations(t()) :: %{String.t() => Revocation.t()}
  def revocations(%__MODULE__{revocations: revocations}), do: revocations

  @spec stage_candidate(t(), Bootstrap.t()) :: {t(), Entry.t()}
  def stage_candidate(%__MODULE__{} = store, %Bootstrap{} = bootstrap) do
    active = active_entry(store)

    if Bootstrap.record_id(bootstrap) == active.record_id do
      entry = active_entry(store)

      next_store = %{
        store
        | last_decision: %{
            action: :staged,
            record_id: entry.record_id,
            activation_eligible?: false,
            reason: :active_record
          }
      }

      emit_replacement_decision(next_store.last_decision)

      {
        next_store,
        entry
      }
    else
      {eligible?, reason} = activation_status(store, active.bootstrap, bootstrap)

      entry =
        entry_for(bootstrap, :candidate,
          activation_eligible?: eligible?,
          activation_reason: reason
        )

      store = put_entry(store, entry)

      next_store = %{
        store
        | last_decision: %{
            action: :staged,
            record_id: entry.record_id,
            activation_eligible?: eligible?,
            reason: reason
          }
      }

      emit_replacement_decision(next_store.last_decision)

      {next_store, entry}
    end
  end

  @spec activate_candidate(t(), String.t()) ::
          {:ok, t(), Entry.t(), Entry.t()} | {:error, atom(), t()}
  def activate_candidate(%__MODULE__{} = store, record_id) when is_binary(record_id) do
    active = active_entry(store)

    case Map.get(store.entries, record_id) do
      nil ->
        {:error, :unknown_bootstrap_candidate, store}

      %Entry{record_id: ^record_id} = entry when record_id == active.record_id ->
        {:ok, store, active, entry}

      %Entry{state: :revoked} ->
        {:error, :bootstrap_revoked, store}

      %Entry{activation_reason: reason}
      when reason in [
             :bootstrap_subject_mismatch,
             :bootstrap_service_mismatch,
             :bootstrap_version_mismatch
           ] ->
        {:error, normalize_activation_reason(reason), store}

      %Entry{} = candidate ->
        entries =
          store.entries
          |> Map.update!(active.record_id, fn %Entry{} = entry ->
            %Entry{
              entry
              | state: :superseded,
                activation_eligible?: false,
                activation_reason: :superseded
            }
          end)
          |> Map.update!(candidate.record_id, fn %Entry{} = entry ->
            %Entry{
              entry
              | state: :active,
                activation_eligible?: false,
                activation_reason: :active_record
            }
          end)

        next_store = %{
          store
          | active_record_id: candidate.record_id,
            entries: entries,
            last_decision: %{
              action: :activated,
              old_record_id: active.record_id,
              record_id: candidate.record_id,
              reason: :operator_requested
            }
        }

        emit_replacement_decision(next_store.last_decision)
        {:ok, next_store, active, Map.fetch!(entries, candidate.record_id)}
    end
  end

  @spec apply_revocation(t(), Revocation.t()) :: {t(), [String.t()]}
  def apply_revocation(%__MODULE__{} = store, %Revocation{} = revocation) do
    affected_record_ids =
      store.entries
      |> Enum.filter(fn {_record_id, %Entry{bootstrap: bootstrap}} ->
        Revocation.matches_bootstrap?(revocation, bootstrap)
      end)
      |> Enum.map(fn {record_id, _entry} -> record_id end)

    entries =
      Enum.reduce(affected_record_ids, store.entries, fn record_id, acc ->
        Map.update!(acc, record_id, fn %Entry{} = entry ->
          %Entry{
            entry
            | state: :revoked,
              activation_eligible?: false,
              activation_reason: :revoked
          }
        end)
      end)

    key = revocation_key(revocation)

    next_store = %{
      store
      | entries: entries,
        revocations: Map.put(store.revocations, key, revocation),
        last_decision: %{
          action: :revoked,
          scope: revocation.scope,
          target: revocation.target,
          affected_record_ids: affected_record_ids
        }
    }

    emit_replacement_decision(next_store.last_decision)
    {next_store, affected_record_ids}
  end

  @spec bootstrap_revoked?(t(), Bootstrap.t()) :: boolean()
  def bootstrap_revoked?(%__MODULE__{revocations: revocations}, %Bootstrap{} = bootstrap) do
    Enum.any?(revocations, fn {_key, revocation} ->
      Revocation.matches_bootstrap?(revocation, bootstrap)
    end)
  end

  @spec authorization_revoked?(t(), String.t()) :: boolean()
  def authorization_revoked?(%__MODULE__{revocations: revocations}, handle)
      when is_binary(handle) do
    Enum.any?(revocations, fn {_key, revocation} ->
      Revocation.matches_authorization_handle?(revocation, handle)
    end)
  end

  def authorization_revoked?(%__MODULE__{}, _handle), do: false

  defp put_entry(%__MODULE__{} = store, %Entry{} = entry) do
    %{store | entries: Map.put(store.entries, entry.record_id, entry)}
  end

  defp entry_for(%Bootstrap{} = bootstrap, state, opts) do
    %Entry{
      record_id: Bootstrap.record_id(bootstrap),
      subject_id: Bootstrap.subject_id(bootstrap),
      service_id: bootstrap.payload.service_id,
      bootstrap: bootstrap,
      state: state,
      inserted_at_ms: System.monotonic_time(:millisecond),
      activation_eligible?: Keyword.get(opts, :activation_eligible?, false),
      activation_reason: Keyword.get(opts, :activation_reason, :stored)
    }
  end

  defp activation_status(store, active_bootstrap, candidate_bootstrap) do
    cond do
      bootstrap_revoked?(store, candidate_bootstrap) ->
        {false, :revoked}

      Bootstrap.subject_id(candidate_bootstrap) != Bootstrap.subject_id(active_bootstrap) ->
        {false, :bootstrap_subject_mismatch}

      candidate_bootstrap.payload.service_id != active_bootstrap.payload.service_id ->
        {false, :bootstrap_service_mismatch}

      candidate_bootstrap.envelope.record_version != active_bootstrap.envelope.record_version ->
        {false, :bootstrap_version_mismatch}

      Bootstrap.record_id(candidate_bootstrap) == Bootstrap.record_id(active_bootstrap) ->
        {false, :active_record}

      newer_bootstrap?(candidate_bootstrap, active_bootstrap) ->
        {true, :eligible}

      true ->
        {false, :bootstrap_not_newer}
    end
  end

  defp newer_bootstrap?(candidate, active) do
    cond do
      candidate.envelope.issued_at > active.envelope.issued_at ->
        true

      candidate.envelope.issued_at == active.envelope.issued_at and
          candidate.envelope.not_after > active.envelope.not_after ->
        true

      true ->
        false
    end
  end

  defp normalize_activation_reason(:revoked), do: :bootstrap_revoked
  defp normalize_activation_reason(reason), do: reason

  defp revocation_key(%Revocation{scope: scope, target: target}), do: "#{scope}:#{target}"

  defp emit_replacement_decision(decision) when is_map(decision) do
    :telemetry.execute(
      [:saffron_server, :bootstrap, :replacement_decision],
      %{count: 1},
      %{
        action: Map.fetch!(decision, :action),
        reason: Map.get(decision, :reason, :not_applicable),
        activation_eligible: Map.get(decision, :activation_eligible?, false)
      }
    )
  end
end

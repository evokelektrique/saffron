defmodule SaffronServer.Bootstrap.Revocation do
  @moduledoc """
  Operator-supplied local revocation descriptor.

  The current server keeps revocation handling local and bounded. It does not
  implement a network revocation distribution plane.
  """

  @type scope :: :bootstrap_record | :bootstrap_subject | :authorization_handle

  @enforce_keys [:scope, :target, :revoked_at, :reason_code]
  defstruct [:scope, :target, :revoked_at, :reason_code]

  @type t :: %__MODULE__{
          scope: scope(),
          target: String.t(),
          revoked_at: non_neg_integer(),
          reason_code: String.t()
        }

  @spec from_source(map() | binary()) :: {:ok, t()} | {:error, atom()}
  def from_source(source)

  def from_source(bytes) when is_binary(bytes) do
    with {:ok, decoded} <- Jason.decode(bytes) do
      from_source(decoded)
    else
      _ -> {:error, :invalid_revocation_encoding}
    end
  end

  def from_source(%{} = input) do
    with {:ok, scope} <- normalize_scope(input),
         {:ok, target} <- normalize_target(input, scope),
         {:ok, revoked_at} <- require_integer(input, :revoked_at),
         {:ok, reason_code} <- require_string(input, :reason_code) do
      {:ok,
       %__MODULE__{
         scope: scope,
         target: target,
         revoked_at: revoked_at,
         reason_code: reason_code
       }}
    end
  end

  def from_source(_source), do: {:error, :invalid_revocation_source}

  @spec from_source!(map() | binary()) :: t()
  def from_source!(source) do
    case from_source(source) do
      {:ok, revocation} -> revocation
      {:error, reason} -> raise ArgumentError, "invalid revocation source: #{inspect(reason)}"
    end
  end

  @spec matches_bootstrap?(t(), SaffronServer.Bootstrap.t()) :: boolean()
  def matches_bootstrap?(%__MODULE__{scope: :bootstrap_record, target: target}, bootstrap) do
    SaffronServer.Bootstrap.record_id(bootstrap) == target
  end

  def matches_bootstrap?(%__MODULE__{scope: :bootstrap_subject, target: target}, bootstrap) do
    SaffronServer.Bootstrap.subject_id(bootstrap) == target
  end

  def matches_bootstrap?(%__MODULE__{}, _bootstrap), do: false

  @spec matches_authorization_handle?(t(), String.t()) :: boolean()
  def matches_authorization_handle?(
        %__MODULE__{scope: :authorization_handle, target: target},
        handle
      )
      when is_binary(handle) do
    target == handle
  end

  def matches_authorization_handle?(%__MODULE__{}, _handle), do: false

  defp normalize_scope(input) do
    case Map.get(input, "scope") || Map.get(input, :scope) do
      "bootstrap_record" -> {:ok, :bootstrap_record}
      :bootstrap_record -> {:ok, :bootstrap_record}
      "bootstrap_subject" -> {:ok, :bootstrap_subject}
      :bootstrap_subject -> {:ok, :bootstrap_subject}
      "authorization_handle" -> {:ok, :authorization_handle}
      :authorization_handle -> {:ok, :authorization_handle}
      _ -> {:error, :invalid_revocation_scope}
    end
  end

  defp normalize_target(input, :bootstrap_record), do: require_string(input, :record_id)
  defp normalize_target(input, :bootstrap_subject), do: require_string(input, :subject_id)

  defp normalize_target(input, :authorization_handle),
    do: require_string(input, :revocation_handle)

  defp require_string(input, key) do
    value = Map.get(input, Atom.to_string(key)) || Map.get(input, key)

    if is_binary(value) and value != "" do
      {:ok, value}
    else
      {:error, :"invalid_#{key}"}
    end
  end

  defp require_integer(input, key) do
    value = Map.get(input, Atom.to_string(key)) || Map.get(input, key)

    if is_integer(value) and value >= 0 do
      {:ok, value}
    else
      {:error, :"invalid_#{key}"}
    end
  end
end

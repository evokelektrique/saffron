defmodule SaffronServer.Exit.EgressResponse do
  @moduledoc """
  Internal bounded egress response contract.

  The current exit implementation produces this struct before encoding it back
  into a one-shot HTTP/1.1 response for reverse-path delivery.
  """

  @enforce_keys [:status, :headers, :body]
  defstruct [:status, :headers, :body]

  @type t :: %__MODULE__{
          status: non_neg_integer(),
          headers: [{binary(), binary()}] | map(),
          body: binary()
        }
end

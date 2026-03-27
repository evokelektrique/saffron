defmodule SaffronServer.Exit.EgressRequest do
  @moduledoc """
  Internal bounded egress request contract.

  The exit coordinator uses this struct after decoding the current HTTP/1.1
  wire format carried over the mesh.
  """

  @enforce_keys [:method, :url, :headers, :body, :scheme, :host, :port]
  defstruct [:method, :url, :headers, :body, :scheme, :host, :port]

  @type t :: %__MODULE__{
          method: binary(),
          url: binary(),
          headers: [{binary(), binary()}],
          body: binary(),
          scheme: :http | :https,
          host: binary(),
          port: pos_integer()
        }
end

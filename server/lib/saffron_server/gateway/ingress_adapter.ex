defmodule SaffronServer.Gateway.IngressAdapter do
  @moduledoc """
  Internal owner-gateway ingress adapter boundary.

  This boundary keeps carrier decoding/encoding, listener runtime integration,
  and operator-facing fronting metadata behind one explicit interface while the
  current DNS-over-UDP QNAME/TXT path remains the only implementation.
  """

  alias SaffronServer.Config.Service
  alias SaffronServer.Gateway.{CarrierFragment, RequestContext}

  @type listener_config :: %{
          protocol: atom(),
          bind_ip: :inet.ip_address(),
          port: non_neg_integer(),
          socket_opts: keyword()
        }

  @type status_fields :: %{
          ingress_adapter: module(),
          zone: String.t() | nil,
          fronting_mode: atom() | nil,
          fronting_public_udp_port: non_neg_integer() | nil,
          fronting_tcp_capable: boolean()
        }

  @type response_decision :: :empty | {:payload, binary()}

  @callback listener_config(Service.t()) :: listener_config()
  @callback status_fields(Service.t()) :: status_fields()

  @callback decode_packet(binary(), Service.t()) ::
              {:ok, RequestContext.t()}
              | {:fragment, RequestContext.t(), CarrierFragment.t()}
              | {:empty, RequestContext.t()}
              | :drop

  @callback encode_response(RequestContext.t(), response_decision(), Service.t()) :: binary()

  @default_impl SaffronServer.Gateway.DnsAdapter

  @spec impl(Service.t()) :: module()
  def impl(%Service{} = service) do
    Map.get(service.opts, :ingress_adapter, @default_impl)
  end
end

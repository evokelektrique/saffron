defmodule SaffronServer.Gateway.CarrierAssemblyTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Gateway.{CarrierAssembly, CarrierFragment, RequestContext}

  setup do
    original_state = :sys.get_state(CarrierAssembly)

    :sys.replace_state(CarrierAssembly, fn state ->
      %{state | messages: %{}}
    end)

    on_exit(fn ->
      :sys.replace_state(CarrierAssembly, fn _state -> original_state end)
    end)

    :ok
  end

  test "does not merge same-source fragments across different request scopes" do
    fragment_0 = fragment(0, 2, "hello ")
    fragment_1 = fragment(1, 2, "world")

    request_a = request_context({:dns_qname_txt, "saffron.test", :txt, :in, true})
    request_b = request_context({:dns_qname_txt, "saffron.test", :txt, :in, false})

    assert {:pending, 1, 2} = CarrierAssembly.submit(fragment_0, request_a)
    assert {:pending, 1, 2} = CarrierAssembly.submit(fragment_1, request_b)
    assert {:ok, "hello world"} = CarrierAssembly.submit(fragment_1, request_a)
  end

  test "keeps different source tuples isolated even when scope matches" do
    fragment_0 = fragment(0, 2, "hello ")
    fragment_1 = fragment(1, 2, "world")
    scope = {:dns_qname_txt, "saffron.test", :txt, :in, true}

    request_a = request_context(scope, {127, 0, 0, 1}, 53001)
    request_b = request_context(scope, {127, 0, 0, 1}, 53002)

    assert {:pending, 1, 2} = CarrierAssembly.submit(fragment_0, request_a)
    assert {:pending, 1, 2} = CarrierAssembly.submit(fragment_1, request_b)
    assert {:ok, "hello world"} = CarrierAssembly.submit(fragment_1, request_a)
  end

  defp fragment(index, total, chunk) do
    %CarrierFragment{
      carrier_id: <<0xAA, 0xBB, 0xCC, 0xDD>>,
      index: index,
      total: total,
      chunk: chunk
    }
  end

  defp request_context(fragment_scope, source_ip \\ {127, 0, 0, 1}, source_port \\ 53001) do
    %RequestContext{
      dns_id: 41,
      rd: elem(fragment_scope, 4),
      domain: ~c"frag.aabbccdd.0.2.payload.saffron.test",
      query: :inet_dns.make_dns_query(domain: ~c"saffron.test", type: :txt, class: :in),
      source_ip: source_ip,
      source_port: source_port,
      fragment_scope: fragment_scope
    }
  end
end

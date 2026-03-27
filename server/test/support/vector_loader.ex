defmodule SaffronServer.Test.VectorLoader do
  @moduledoc false

  @vectors_dir Path.expand("../../../docs/testing/vectors", __DIR__)

  @spec load!(String.t()) :: map()
  def load!(id) when is_binary(id) do
    @vectors_dir
    |> Path.join("#{id}.yaml")
    |> YamlElixir.read_from_file!()
  end

  @spec hex!(String.t()) :: binary()
  def hex!(value) when is_binary(value) do
    Base.decode16!(String.upcase(value), case: :mixed)
  end
end

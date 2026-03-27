defmodule SaffronServer.Core.FragmentBudget do
  @moduledoc """
  Conservative transport sizing helper derived from the budget model.
  """

  alias SaffronServer.Config.Profile

  @type budget_class :: :b0 | :b1 | :b2 | :b3 | :b4
  @type queue_pressure :: :low | :normal | :high

  @class_caps %{
    b0: 0,
    b1: 64,
    b2: 256,
    b3: 768,
    b4: 1400
  }

  @mode_factors %{
    scarce: 0.75,
    steady: 1.0,
    opportunistic: 1.25
  }

  @spec conservative_payload_budget(
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          non_neg_integer()
  def conservative_payload_budget(
        carrier_budget,
        carrier_overhead,
        protocol_overhead,
        security_overhead,
        policy_reserve
      ) do
    (carrier_budget - carrier_overhead - protocol_overhead - security_overhead - policy_reserve)
    |> max(0)
  end

  @spec choose_fragment_budget(
          budget_class(),
          Profile.mode(),
          queue_pressure(),
          boolean(),
          non_neg_integer()
        ) ::
          non_neg_integer()
  def choose_fragment_budget(
        budget_class,
        mode,
        queue_pressure,
        retransmission_pressure?,
        usable_payload_budget
      )
      when budget_class in [:b0, :b1, :b2, :b3, :b4] and
             mode in [:scarce, :steady, :opportunistic] do
    class_cap = Map.fetch!(@class_caps, budget_class)
    mode_cap = trunc(class_cap * Map.fetch!(@mode_factors, mode))

    pressure_cap =
      case queue_pressure do
        :low -> mode_cap
        :normal -> trunc(mode_cap * 0.85)
        :high -> trunc(mode_cap * 0.5)
      end

    retransmit_cap =
      if retransmission_pressure?, do: trunc(pressure_cap * 0.5), else: pressure_cap

    min(usable_payload_budget, max(retransmit_cap, 0))
  end

  @spec downgrade(budget_class()) :: budget_class()
  def downgrade(:b0), do: :b0
  def downgrade(:b1), do: :b0
  def downgrade(:b2), do: :b1
  def downgrade(:b3), do: :b2
  def downgrade(:b4), do: :b3

  @spec upgrade(budget_class()) :: budget_class()
  def upgrade(:b0), do: :b1
  def upgrade(:b1), do: :b2
  def upgrade(:b2), do: :b3
  def upgrade(:b3), do: :b4
  def upgrade(:b4), do: :b4
end

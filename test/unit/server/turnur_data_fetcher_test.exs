defmodule WandererApp.Server.TurnurDataFetcherTest do
  # async: false because the tests share the fetcher's global cache key
  use ExUnit.Case, async: false

  alias WandererApp.Server.TurnurDataFetcher

  @cache_key :turnur_data_fetcher

  @turnur_id 30_002_086
  @jita_id 30_000_142
  @amarr_id 30_002_187

  describe "parse_signatures/1" do
    for remaining_hours <- [0, 1] do
      test "marks hole with #{remaining_hours}h remaining as EOL" do
        signature = build_signature(@jita_id, unquote(remaining_hours))

        assert [%{time_status: 1}] = TurnurDataFetcher.parse_signatures([signature])
      end
    end

    for remaining_hours <- [2, 13] do
      test "marks hole with #{remaining_hours}h remaining as not EOL" do
        signature = build_signature(@jita_id, unquote(remaining_hours))

        assert [%{time_status: 0}] = TurnurDataFetcher.parse_signatures([signature])
      end
    end
  end

  describe "get_chain_pairs/1" do
    setup :cache_fresh_and_eol_holes

    test "returns only the fresh hole when EOL holes are excluded" do
      params = %{include_eol: false, include_frig: true, include_mass_crit: true}

      assert {:ok, pairs} = TurnurDataFetcher.get_chain_pairs(params)
      assert pairs == [%{first: @turnur_id, second: @jita_id}]
    end

    test "returns both holes when EOL holes are included" do
      params = %{include_eol: true, include_frig: true, include_mass_crit: true}

      assert {:ok, pairs} = TurnurDataFetcher.get_chain_pairs(params)

      assert pairs == [
               %{first: @turnur_id, second: @jita_id},
               %{first: @turnur_id, second: @amarr_id}
             ]
    end
  end

  defp cache_fresh_and_eol_holes(_context) do
    on_exit(fn -> WandererApp.Cache.delete(@cache_key) end)

    holes =
      TurnurDataFetcher.parse_signatures([
        build_signature(@jita_id, 13),
        build_signature(@amarr_id, 1)
      ])

    WandererApp.Cache.put(@cache_key, holes)

    :ok
  end

  # Mirrors the fields the fetcher reads from the EVE Scout signatures response
  defp build_signature(out_system_id, remaining_hours) do
    %{
      "in_system_id" => @turnur_id,
      "out_system_id" => out_system_id,
      "max_ship_size" => "large",
      "remaining_hours" => remaining_hours
    }
  end
end

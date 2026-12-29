defmodule WandererApp.Map.MapCacheUpdatesTest do
  use ExUnit.Case, async: true

  @jita 30_000_142
  @amarr 30_002_187
  @dodixie 30_002_659
  @rens 30_002_510
  @hek 30_002_053

  setup :create_map_id

  describe "overlapping changes to one map" do
    test "keeps every system change", %{map_id: map_id} do
      map =
        cache_map(map_id, %{
          systems: %{@jita => system(@jita, "Jita"), @amarr => system(@amarr, "Amarr")}
        })

      assert_all_kept(
        map,
        [
          fn -> WandererApp.Map.add_system(map_id, system(@dodixie, "Dodixie")) end,
          fn -> WandererApp.Map.add_systems!(map, [system(@rens, "Rens")]) end,
          fn ->
            WandererApp.Map.update_system_by_solar_system_id(map_id, system(@jita, "Trade hub"))
          end,
          fn -> WandererApp.Map.remove_system(map_id, @amarr) end
        ],
        %{
          systems: %{
            @jita => system(@jita, "Trade hub"),
            @dodixie => system(@dodixie, "Dodixie"),
            @rens => system(@rens, "Rens")
          }
        }
      )
    end

    test "keeps every connection change", %{map_id: map_id} do
      map =
        cache_map(map_id, %{
          connections:
            connections([connection(@jita, @amarr, "old"), connection(@jita, @dodixie, "old")])
        })

      assert_all_kept(
        map,
        [
          fn -> WandererApp.Map.add_connection(map_id, connection(@jita, @rens, "new")) end,
          fn -> WandererApp.Map.add_connections!(map, [connection(@jita, @hek, "new")]) end,
          fn -> WandererApp.Map.update_connection(map_id, connection(@jita, @amarr, "new")) end,
          fn -> WandererApp.Map.remove_connection(map_id, connection(@jita, @dodixie, "old")) end
        ],
        %{
          connections:
            connections([
              connection(@jita, @amarr, "new"),
              connection(@jita, @rens, "new"),
              connection(@jita, @hek, "new")
            ])
        }
      )
    end

    test "keeps every hub change", %{map_id: map_id} do
      map = cache_map(map_id, %{hubs: ["#{@jita}", "#{@amarr}"]})

      assert_all_kept(
        map,
        [
          fn -> WandererApp.Map.add_hub(map_id, %{solar_system_id: @rens}) end,
          fn -> WandererApp.Map.remove_hub(map_id, %{solar_system_id: @amarr}) end
        ],
        %{hubs: ["#{@rens}", "#{@jita}"]}
      )
    end

    test "keeps every character change", %{map_id: map_id} do
      map = cache_map(map_id, %{characters: ["tracked", "leaving"]})

      assert_all_kept(
        map,
        [
          fn -> WandererApp.Map.add_character(map_id, %{id: "joining"}) end,
          fn -> WandererApp.Map.add_characters!(map, [%{character_id: "loaded"}]) end,
          fn -> WandererApp.Map.remove_character(map_id, "leaving") end
        ],
        %{characters: ["joining", "loaded", "tracked"]}
      )
    end

    test "keeps the first of two duplicates", %{map_id: map_id} do
      map = cache_map(map_id, %{})
      first = connection(@jita, @amarr, "first")

      run_overlapping(map_id, [
        fn -> WandererApp.Map.add_system(map_id, system(@jita, "first")) end,
        fn -> WandererApp.Map.add_system(map_id, system(@jita, "second")) end,
        fn -> WandererApp.Map.add_connection(map_id, first) end,
        fn -> WandererApp.Map.add_connection(map_id, connection(@amarr, @jita, "reverse")) end
      ])

      assert WandererApp.Map.get_map(map_id) ==
               {:ok,
                %{
                  map
                  | systems: %{@jita => system(@jita, "first")},
                    connections: connections([first])
                }}
    end
  end

  test "creates no entry when an uncached map has nothing to remove", %{map_id: map_id} do
    assert WandererApp.Map.remove_system(map_id, @jita) == :ok
    assert WandererApp.Map.remove_hub(map_id, %{solar_system_id: @jita}) == :ok
    assert WandererApp.Map.remove_character(map_id, "leaving") == :ok

    assert WandererApp.Map.get_map(map_id) == {:error, :not_found}
  end

  # Runs the changes in both orders, because a change that writes first cannot overwrite another.
  defp assert_all_kept(%{map_id: map_id} = map, changes, expected) do
    for ordered <- [changes, Enum.reverse(changes)] do
      WandererApp.Map.update_map(map_id, map)
      run_overlapping(map_id, ordered)

      assert {:ok, updated} = WandererApp.Map.get_map(map_id)

      # New characters go to the front, so their order depends on the order of the changes
      assert Map.update!(updated, :characters, &Enum.sort/1) == Map.merge(map, expected)
    end
  end

  # Cachex runs the transactions of a cache one at a time in one process. This holds that process
  # until every change is waiting for it, so the changes overlap on every run. It then lets them
  # through in the given order.
  defp run_overlapping(map_id, changes) do
    test_pid = self()

    holder =
      Task.async(fn ->
        Cachex.transaction(:map_cache, [map_id], fn _cache ->
          send(test_pid, {:holding, self()})
          assert_receive {:changes, pids}, 5_000

          pids
          |> Enum.map(fn pid ->
            assert_receive {:"$gen_call", {^pid, _tag}, _request} = call, 5_000
            call
          end)
          |> Enum.each(&send(self(), &1))
        end)
      end)

    assert_receive {:holding, cache_pid}, 5_000

    tasks = Enum.map(changes, &Task.async/1)
    send(cache_pid, {:changes, Enum.map(tasks, & &1.pid)})

    assert {:ok, :ok} = Task.await(holder, 10_000)
    Task.await_many(tasks)
  end

  defp create_map_id(_context) do
    map_id = Ecto.UUID.generate()
    on_exit(fn -> WandererApp.Map.delete_map(map_id) end)

    {:ok, map_id: map_id}
  end

  defp cache_map(map_id, attrs) do
    map = struct!(%WandererApp.Map{map_id: map_id, name: "Home"}, attrs)
    WandererApp.Map.update_map(map_id, map)

    map
  end

  defp system(solar_system_id, name), do: %{solar_system_id: solar_system_id, name: name}

  defp connection(source, target, info),
    do: %{solar_system_source: source, solar_system_target: target, custom_info: info}

  defp connections(list),
    do: Map.new(list, &{"#{&1.solar_system_source}_#{&1.solar_system_target}", &1})
end

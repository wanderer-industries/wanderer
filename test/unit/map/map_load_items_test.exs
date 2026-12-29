defmodule WandererApp.Map.MapLoadItemsTest do
  use ExUnit.Case, async: true

  @jita 30_000_142
  @amarr 30_002_187
  @dodixie 30_002_659

  setup :create_map_id

  describe "add_systems!/2" do
    test "keeps the first system for each id and the rest of the map", %{map_id: map_id} do
      cached = system(@jita, "cached")
      map = cache_map(map_id, %{systems: %{@jita => cached}})

      result =
        WandererApp.Map.add_systems!(map, [
          system(@amarr, "first"),
          system(@jita, "duplicate of cached"),
          system(@amarr, "second")
        ])

      assert result == map

      assert WandererApp.Map.get_map(map_id) ==
               {:ok, %{map | systems: %{@jita => cached, @amarr => system(@amarr, "first")}}}
    end

    test "creates the entry when the map is not cached", %{map_id: map_id} do
      map = %{map_id: map_id}

      assert WandererApp.Map.add_systems!(map, []) == map
      assert WandererApp.Map.get_map(map_id) == {:error, :not_found}

      assert WandererApp.Map.add_systems!(map, [system(@jita, "first")]) == map

      assert WandererApp.Map.get_map(map_id) ==
               {:ok, %{systems: %{@jita => system(@jita, "first")}}}
    end
  end

  describe "add_connections!/2" do
    test "keeps the first connection for each pair in either direction", %{map_id: map_id} do
      cached = connection(@jita, @amarr, "cached")
      map = cache_map(map_id, %{connections: %{"#{@jita}_#{@amarr}" => cached}})
      first = connection(@amarr, @dodixie, "first")

      result =
        WandererApp.Map.add_connections!(map, [
          first,
          connection(@amarr, @jita, "reverse of cached"),
          connection(@amarr, @dodixie, "duplicate"),
          connection(@dodixie, @amarr, "reverse of first")
        ])

      assert result == map

      assert WandererApp.Map.get_map(map_id) ==
               {:ok,
                %{
                  map
                  | connections: %{
                      "#{@jita}_#{@amarr}" => cached,
                      "#{@amarr}_#{@dodixie}" => first
                    }
                }}
    end

    test "creates the entry when the map is not cached", %{map_id: map_id} do
      map = %{map_id: map_id}
      first = connection(@jita, @amarr, "first")

      assert WandererApp.Map.add_connections!(map, []) == map
      assert WandererApp.Map.get_map(map_id) == {:error, :not_found}

      assert WandererApp.Map.add_connections!(map, [first]) == map

      assert WandererApp.Map.get_map(map_id) ==
               {:ok, %{connections: %{"#{@jita}_#{@amarr}" => first}}}
    end
  end

  defp create_map_id(_context) do
    map_id = Ecto.UUID.generate()
    on_exit(fn -> WandererApp.Map.delete_map(map_id) end)

    {:ok, map_id: map_id}
  end

  defp cache_map(map_id, attrs) do
    map = struct!(%WandererApp.Map{map_id: map_id, name: "Home", hubs: ["#{@jita}"]}, attrs)
    WandererApp.Map.update_map(map_id, map)

    map
  end

  defp system(solar_system_id, name), do: %{solar_system_id: solar_system_id, name: name}

  defp connection(source, target, info),
    do: %{solar_system_source: source, solar_system_target: target, custom_info: info}
end

defmodule WandererAppWeb.MapCharactersLocationTest do
  @moduledoc """
  The map character endpoints return each character's current location, ship
  and online status, and exactly the character fields the OpenAPI spec documents.
  Online status is the tracker's, reported only while a running tracker pool
  holds the character.
  """
  use WandererAppWeb.ApiCase, async: false

  alias WandererApp.Character.Tracker
  alias WandererAppWeb.Factory

  @solar_system_id 31_000_005

  setup :setup_map_authentication_without_server
  setup :create_located_tracked_character

  test "GET tracked-characters returns the character's location, ship and online status",
       %{conn: conn, map: map} do
    assert %{"data" => [%{"character" => character}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)

    assert %{
             "solar_system_id" => @solar_system_id,
             "structure_id" => nil,
             "station_id" => nil,
             "ship" => 587,
             "ship_name" => "Rifter",
             "online" => true
           } = character
  end

  test "GET user-characters returns the character's location, ship and online status",
       %{conn: conn, map: map} do
    assert %{"data" => [%{"characters" => [character]}]} =
             conn |> get("/api/maps/#{map.slug}/user-characters") |> json_response(200)

    assert %{"solar_system_id" => @solar_system_id, "ship" => 587, "online" => true} = character
  end

  test "returns the stored location when the character is not cached",
       %{conn: conn, map: map, character: character} do
    # The first request warms the map owner lookup, which would otherwise load
    # every map character back into the cache before the controller runs.
    conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)
    Cachex.del(:character_cache, character.id)

    assert %{"data" => [%{"character" => returned}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)

    assert {:ok, nil} = Cachex.get(:character_cache, character.id)

    assert %{"solar_system_id" => @solar_system_id, "ship" => 587, "online" => true} = returned
  end

  test "reports online status as unknown without tracker state",
       %{conn: conn, map: map, character: character} do
    Cachex.del(:character_state_cache, character.id)

    assert %{"data" => [%{"character" => %{"online" => nil}}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)
  end

  test "reports online status as unknown when no running pool holds the character",
       %{conn: conn, map: map, character: character} do
    Registry.unregister(:unique_tracker_pool_registry, {:location_fixture, character.id})

    assert %{"data" => [%{"character" => %{"online" => nil}}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)
  end

  test "does not report a deleted character's last location",
       %{conn: conn, map: map, character: character} do
    {:ok, _} = WandererApp.Api.Character.mark_as_deleted(character)
    Cachex.del(:character_cache, character.id)

    assert %{"data" => [%{"character" => returned}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)

    assert %{"solar_system_id" => nil, "ship" => nil, "ship_name" => nil, "online" => nil} =
             returned
  end

  test "character-activity documents identity fields only", %{conn: conn} do
    %{"paths" => %{"/api/map/character-activity" => %{"get" => operation}}} =
      conn |> get("/api/openapi") |> json_response(200)

    character =
      operation["responses"]["200"]["content"]["application/json"]["schema"]["properties"][
        "data"
      ]["items"]["properties"]["character"]

    assert character["properties"] |> Map.keys() |> Enum.sort() ==
             ~w(alliance_id alliance_ticker corporation_id corporation_ticker eve_id name)
  end

  test "GET tracked-characters returns exactly the documented character fields",
       %{conn: conn, map: map} do
    documented =
      conn
      |> documented_character_fields("/api/maps/{map_identifier}/tracked-characters", fn data ->
        data["items"]["properties"]["character"]
      end)

    assert %{"data" => [%{"character" => character}]} =
             conn |> get("/api/maps/#{map.slug}/tracked-characters") |> json_response(200)

    assert MapSet.new(Map.keys(character)) == documented
  end

  test "GET user-characters returns exactly the documented character fields",
       %{conn: conn, map: map} do
    documented =
      conn
      |> documented_character_fields("/api/maps/{map_identifier}/user-characters", fn data ->
        data["items"]["properties"]["characters"]["items"]
      end)

    assert %{"data" => [%{"characters" => [character]}]} =
             conn |> get("/api/maps/#{map.slug}/user-characters") |> json_response(200)

    assert MapSet.new(Map.keys(character)) == documented
  end

  # A tracked character with every optional field populated, online in its
  # tracker state and held by a running pool. The character cache, loaded from the
  # database, says offline; the database copy of online is never updated.
  defp create_located_tracked_character(%{map: map}) do
    unless Process.whereis(:unique_tracker_pool_registry) do
      start_supervised!({Registry, keys: :unique, name: :unique_tracker_pool_registry})
    end

    user = Factory.insert(:user, %{})

    character =
      Factory.insert(:character, %{
        user_id: user.id,
        alliance_id: 99_000_001,
        alliance_name: "Test Alliance",
        alliance_ticker: "TALLY"
      })

    {:ok, character} =
      WandererApp.Api.Character.update_location(character, %{
        solar_system_id: @solar_system_id,
        structure_id: nil,
        station_id: nil
      })

    {:ok, _character} =
      WandererApp.Api.Character.update_ship(character, %{
        ship: 587,
        ship_name: "Rifter",
        ship_item_id: 1
      })

    WandererApp.Character.update_character(character.id, %{online: false})

    Cachex.put(
      :character_state_cache,
      character.id,
      Tracker.new(character_id: character.id, is_online: true)
    )

    # The test process stands in for a running tracker pool holding the character.
    Registry.register(:unique_tracker_pool_registry, {:location_fixture, character.id}, [
      character.id
    ])

    on_exit(fn ->
      Cachex.del(:character_cache, character.id)
      Cachex.del(:character_state_cache, character.id)
    end)

    Factory.insert(:map_character_settings, %{
      map_id: map.id,
      character_id: character.id,
      tracked: true
    })

    %{character: character}
  end

  defp documented_character_fields(conn, path, character_schema_in) do
    %{"paths" => %{^path => %{"get" => operation}}} =
      conn |> get("/api/openapi") |> json_response(200)

    data =
      operation["responses"]["200"]["content"]["application/json"]["schema"]["properties"][
        "data"
      ]

    data |> character_schema_in.() |> Map.fetch!("properties") |> Map.keys() |> MapSet.new()
  end
end

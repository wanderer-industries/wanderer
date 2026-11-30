defmodule WandererApp.ExternalEvents.CharacterEventFieldsTest do
  use WandererApp.DataCase, async: false

  alias WandererApp.Api.Character
  alias WandererApp.ExternalEvents.Event
  alias WandererAppWeb.Factory

  # station_id is left unset, so it keeps its %Ash.NotLoaded{} default.
  @character %Character{
    id: "7d1a5f3e-0000-4000-8000-000000000001",
    eve_id: "2000000004",
    name: "Test Pilot",
    corporation_id: 1_000_004,
    corporation_ticker: "TEST",
    alliance_id: 99_000_001,
    online: true,
    solar_system_id: 31_000_005,
    structure_id: 1_035_000_000_001,
    ship: 587,
    ship_name: "Scout",
    access_token: "secret-access-token",
    refresh_token: "secret-refresh-token"
  }

  @expected %{
    "id" => "7d1a5f3e-0000-4000-8000-000000000001",
    "character_id" => "7d1a5f3e-0000-4000-8000-000000000001",
    "character_eve_id" => "2000000004",
    "name" => "Test Pilot",
    "corporation_id" => 1_000_004,
    "alliance_id" => 99_000_001,
    "online" => true,
    "solar_system_id" => 31_000_005,
    "structure_id" => 1_035_000_000_001,
    "ship_type_id" => 587,
    "ship_name" => "Scout"
  }

  test "characters_updated sends each character's location, ship and online status" do
    event =
      Event.new("map-id", :characters_updated, %{
        characters: [@character],
        timestamp: DateTime.utc_now()
      })

    assert %{"payload" => %{"characters" => [character]}} = Event.to_json(event)
    assert character == @expected
  end

  test "character_added sends the character's location, ship and online status" do
    event = Event.new("map-id", :character_added, @character)

    assert Event.to_json(event)["payload"] == @expected
  end

  test "character events never carry ESI tokens" do
    event = Event.new("map-id", :character_added, @character)
    json = event |> Event.to_json() |> Jason.encode!()

    refute json =~ "secret-access-token"
    refute json =~ "secret-refresh-token"
  end

  test "a character loaded from the database keeps its decrypted location" do
    character = Factory.insert(:character, %{eve_id: "2000000005", name: "Loaded Pilot"})
    {:ok, _} = Character.update_location(character, %{solar_system_id: 31_000_005})
    {:ok, _} = Character.update_ship(character, %{ship: 587, ship_name: "Scout"})
    {:ok, loaded} = Character.by_id(character.id)

    event = Event.new("map-id", :characters_updated, %{characters: [loaded]})

    assert %{"payload" => %{"characters" => [sent]}} = Event.to_json(event)
    assert sent["character_eve_id"] == "2000000005"
    assert sent["solar_system_id"] == 31_000_005
    assert sent["ship_type_id"] == 587
    refute Map.has_key?(sent, "station_id")
  end
end

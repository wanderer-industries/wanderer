defmodule WandererApp.Map.MapTransferTest do
  @moduledoc """
  The export/import round trip.

  Covers the three things the shape of this feature rests on: what comes out of a map goes back
  into an empty one, running the same document twice adds nothing the second time, and a system
  deleted from the target comes back with the attributes the document carries for it.
  """

  use WandererApp.DataCase

  import WandererApp.MapTestHelpers

  alias WandererApp.Api.MapSystemSignature
  alias WandererApp.Api
  alias WandererApp.Map.Operations.Transfer
  alias WandererApp.Map.Maintenance
  alias WandererApp.Map.Server

  @system_a 31_000_101
  @system_b 31_000_102

  setup do
    setup_transfer_test_systems()

    for {id, name} <- [{@system_a, "J101101"}, {@system_b, "J101102"}, {30_000_142, "Jita"}] do
      insert(:solar_system, %{solar_system_id: id, solar_system_name: name})
    end

    :ok
  end

  describe "export/2 then import/5" do
    test "carries systems, their attributes, connections and signatures into an empty map" do
      source = start_test_map()
      target = start_test_map()

      seed_source_map(source)

      {:ok, document} = Transfer.export(source.map_id)

      assert document["version"] == 2
      assert length(document["systems"]) == 2
      assert length(document["connections"]) == 1
      assert length(document["signatures"]) == 1

      {:ok, stats} =
        import_map(target.map_id, document, target.user_id, target.character_id)

      assert %{systems: 2, connections: 1, signatures: 1} = stats

      assert wait_for_system_on_map(target.map_id, @system_a)
      assert wait_for_system_on_map(target.map_id, @system_b)

      {:ok, system} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert system.custom_name == "Home"
      assert system.description == "staging"
      assert system.tag == "A"
      assert system.status == 1
      assert system.temporary_name == "HS-1"
      assert system.position_x == 120
      assert system.position_y == 240

      {:ok, connections} = WandererApp.MapConnectionRepo.get_by_map(target.map_id)
      assert length(connections) == 1

      {:ok, signatures} = MapSystemSignature.by_system_id(system.id)
      assert [%{eve_id: "ABC-123", name: "Wormhole"}] = signatures

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "without signatures, no system comes out linked to a signature the target never gets" do
      source = start_test_map()
      target = start_test_map()

      seed_source_map(source)

      Server.update_system_linked_sig_eve_id(source.map_id, %{
        solar_system_id: @system_a,
        linked_sig_eve_id: "ABC-123"
      })

      {:ok, document} = Transfer.export(source.map_id, include_signatures: false)

      assert document["signatures"] == []
      refute Enum.any?(document["systems"], &Map.has_key?(&1, "linked_sig_eve_id"))

      # a document exported with signatures, imported without them, must not carry the link
      # over either
      {:ok, full_document} = Transfer.export(source.map_id)

      assert Enum.any?(full_document["systems"], &(&1["linked_sig_eve_id"] == "ABC-123"))

      {:ok, stats} =
        import_map(target.map_id, full_document, target.user_id, target.character_id,
          include_signatures: false
        )

      assert stats.signatures == 0

      {:ok, system} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert system.linked_sig_eve_id in [nil, ""]
      assert {:ok, []} = MapSystemSignature.by_system_id(system.id)

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "a second import of the same document adds nothing and says so" do
      source = start_test_map()
      target = start_test_map()

      seed_source_map(source)

      {:ok, document} = Transfer.export(source.map_id)

      {:ok, _first} =
        import_map(target.map_id, document, target.user_id, target.character_id)

      assert wait_for_system_on_map(target.map_id, @system_a)

      {:ok, second} =
        import_map(target.map_id, document, target.user_id, target.character_id)

      # the counts are the only feedback anyone gets about an import being safe to re-run, so a
      # no-op has to report zeroes rather than the size of the document
      assert Enum.all?(second, fn {_section, count} -> count == 0 end)

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "a deleted system is restored with changed attributes and position from the file" do
      source = start_test_map()
      target = start_test_map()

      seed_source_map(source)

      {:ok, document} = Transfer.export(source.map_id)
      {:ok, _} = import_map(target.map_id, document, target.user_id, target.character_id)

      assert wait_for_system_on_map(target.map_id, @system_a)

      :ok = Server.delete_systems(target.map_id, [@system_a], target.user_id, target.character_id)

      refute system_visible?(target.map_id, @system_a)

      document =
        Map.update!(document, "systems", fn systems ->
          Enum.map(systems, fn system ->
            if system["solar_system_id"] == @system_a do
              Map.merge(system, %{
                "name" => "Restored system",
                "custom_name" => "New Home",
                "description" => nil,
                "tag" => "B",
                "status" => 3,
                "temporary_name" => "LS-2",
                "locked" => true,
                "position" => %{"x" => 700, "y" => 800}
              })
            else
              system
            end
          end)
        end)

      {:ok, stats} =
        import_map(target.map_id, document, target.user_id, target.character_id)

      assert stats.systems == 1

      assert wait_for_system_on_map(target.map_id, @system_a)

      {:ok, system} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert system.name == "Restored system"
      assert system.custom_name == "New Home"
      assert system.description == nil
      assert system.tag == "B"
      assert system.status == 3
      assert system.temporary_name == "LS-2"
      assert system.locked
      assert system.position_x == 700 and system.position_y == 800

      assert {:ok, %{systems: 0}} =
               import_map(target.map_id, document, target.user_id, target.character_id)

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "restoring a deleted system respects the excluded metadata section" do
      target = start_test_map()

      :ok =
        Server.add_system(
          target.map_id,
          %{solar_system_id: @system_a, coordinates: %{"x" => 120, "y" => 240}},
          target.user_id,
          target.character_id
        )

      Server.update_system_custom_name(target.map_id, %{
        solar_system_id: @system_a,
        custom_name: "Keep this name"
      })

      :ok = Server.delete_systems(target.map_id, [@system_a], target.user_id, target.character_id)
      refute system_visible?(target.map_id, @system_a)

      document = %{
        "version" => 2,
        "systems" => [
          %{
            "solar_system_id" => @system_a,
            "name" => "Excluded name",
            "custom_name" => "Excluded custom name",
            "status" => 3,
            "position" => %{"x" => 700, "y" => 800}
          }
        ]
      }

      assert {:ok, %{systems: 1}} =
               import_map(target.map_id, document, target.user_id, target.character_id,
                 include_system_metadata: false
               )

      system = Api.MapSystem.read_all_by_map!(%{map_id: target.map_id}) |> hd()
      assert system.visible
      assert system.name == "J101101"
      assert system.custom_name == "Keep this name"
      assert system.status == 0
      assert system.position_x == 700 and system.position_y == 800
      cleanup_test_data(target.map_id)
    end
  end

  describe "import/5 with a document it cannot read" do
    test "refuses another version and anything that is not a document" do
      %{map_id: map_id, user_id: user_id, character_id: character_id} = start_test_map()

      assert {:error, {:unsupported_version, 99}} =
               import_map(map_id, %{"version" => 99}, user_id, character_id)

      assert {:error, :invalid_document} = import_map(map_id, %{}, user_id, character_id)

      cleanup_test_data(map_id)
    end
  end

  describe "complete and selective transfers" do
    test "skips connection timestamps and preserves target runtime state" do
      source = start_test_map()
      target = start_test_map()
      seed_source_map(source)
      [source_connection] = Api.MapConnection.read_by_map!(%{map_id: source.map_id})
      start_time = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-300)
      eol_time = DateTime.add(start_time, 240)

      source_connection
      |> Ash.Changeset.for_update(:update, %{time_status: 1})
      |> Ash.update!(atomic_upgrade?: false)

      WandererApp.Map.Server.ConnectionsImpl.set_start_time(
        source.map_id,
        source_connection.id,
        start_time
      )

      WandererApp.Cache.put(
        "map_#{source.map_id}:conn_#{source_connection.id}:mark_eol_time",
        eol_time
      )

      Api.MapState.create!(%{
        map_id: source.map_id,
        connections_start_time: %{source_connection.id => start_time},
        connections_eol_time: %{source_connection.id => eol_time}
      })

      {:ok, document} = Transfer.export(source.map_id)
      [exported_connection] = document["connections"]
      assert exported_connection["time_status"] == 1
      refute Map.has_key?(exported_connection, "start_time")
      refute Map.has_key?(exported_connection, "eol_time")

      {:ok, _} = import_map(target.map_id, document, target.user_id, target.character_id)
      [target_connection] = Api.MapConnection.read_by_map!(%{map_id: target.map_id})
      assert target_connection.time_status == 1

      state =
        Api.MapState.create!(%{
          map_id: target.map_id,
          connections_start_time: %{target_connection.id => start_time},
          connections_eol_time: %{target_connection.id => eol_time}
        })

      WandererApp.Map.Server.ConnectionsImpl.set_start_time(
        target.map_id,
        target_connection.id,
        start_time
      )

      WandererApp.Cache.put(
        "map_#{target.map_id}:conn_#{target_connection.id}:mark_eol_time",
        eol_time
      )

      legacy_connection =
        Map.merge(exported_connection, %{
          "start_time" => "ignored legacy value",
          "eol_time" => %{"ignored" => true},
          "mass_status" => 2
        })

      legacy_document = Map.put(document, "connections", [legacy_connection])

      assert {:ok, %{connections: 1}} =
               import_map(
                 target.map_id,
                 legacy_document,
                 target.user_id,
                 target.character_id,
                 overwrite_existing: true
               )

      [updated_connection] = Api.MapConnection.read_by_map!(%{map_id: target.map_id})
      assert updated_connection.time_status == 1
      assert updated_connection.mass_status == 2
      updated_state = Api.MapState.by_map_id!(target.map_id)
      assert updated_state.connections_start_time == state.connections_start_time
      assert updated_state.connections_eol_time == state.connections_eol_time
      assert updated_state.updated_at == state.updated_at

      assert WandererApp.Cache.get("map_#{target.map_id}:conn_#{target_connection.id}:start_time") ==
               start_time

      assert WandererApp.Cache.get(
               "map_#{target.map_id}:conn_#{target_connection.id}:mark_eol_time"
             ) == eol_time

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "round trips hidden systems, comments, structures, hubs and settings" do
      source = start_test_map()
      target = start_test_map()
      seed_source_map(source)
      source_map = Api.Map.by_id!(source.map_id)
      original_target = Api.Map.by_id!(target.map_id)
      acl = insert(:access_list, %{owner_id: target.character_id})
      insert(:map_access_list, %{map_id: target.map_id, access_list_id: acl.id})

      [a, b] =
        Api.MapSystem.read_all_by_map!(%{map_id: source.map_id})
        |> Enum.sort_by(& &1.solar_system_id)

      Api.MapSystem.update_visible!(b, %{visible: false})

      Api.MapSystemComment.create!(%{
        system_id: a.id,
        character_id: source.character_id,
        text: "Scout note"
      })

      Api.MapSystemStructure.create!(%{
        system_id: b.id,
        solar_system_id: @system_b,
        solar_system_name: b.name,
        structure_type_id: "35832",
        structure_type: "Astrahus",
        name: "Home citadel",
        notes: "Reinforced",
        character_eve_id: "90000001",
        end_time: ~U[2026-12-19 12:00:00.000000Z]
      })

      Api.Map.update_hubs!(source_map, %{hubs: [to_string(@system_a), "30000142"]})
      Api.Map.update!(source_map, %{description: "Shared map", only_tracked_characters: true})

      Api.Map.update_options!(source_map, %{
        options: ~s({"layout":"top_to_bottom","show_temp_system_name":"true"})
      })

      actor = Api.Character.by_id!(source.character_id)

      Api.MapDefaultSettings.create!(%{map_id: source.map_id, settings: ~s({"theme":"default"})},
        actor: actor
      )

      {:ok, exported} = Transfer.export(source.map_id)
      document = exported |> Jason.encode!() |> Jason.decode!()
      refute Map.has_key?(document["map_settings"], "owner_id")
      refute Map.has_key?(document["map_settings"], "public_api_key")

      assert Enum.find(document["systems"], &(&1["solar_system_id"] == @system_b))["visible"] ==
               false

      assert {:ok, %{systems: 2, comments: 1, structures: 1, hubs: 2, default_settings: 1}} =
               import_map(target.map_id, document, target.user_id, target.character_id)

      target_map = Api.Map.by_id!(target.map_id)
      assert target_map.name == original_target.name
      assert target_map.slug == original_target.slug
      assert target_map.owner_id == original_target.owner_id
      assert [%{id: acl_id}] = Ash.load!(target_map, :acls).acls
      assert acl_id == acl.id
      assert target_map.description == "Shared map"
      assert target_map.only_tracked_characters
      assert target_map.hubs == [to_string(@system_a), "30000142"]
      assert target_map.options == document["map_settings"]["options"]

      assert [%{settings: ~s({"theme":"default"})}] =
               Api.MapDefaultSettings.get_by_map_id!(%{map_id: target.map_id})

      target_a =
        Enum.find(
          Api.MapSystem.read_all_by_map!(%{map_id: target.map_id}),
          &(&1.solar_system_id == @system_a)
        )

      target_b =
        Enum.find(
          Api.MapSystem.read_all_by_map!(%{map_id: target.map_id}),
          &(&1.solar_system_id == @system_b)
        )

      refute target_b.visible
      refute Map.has_key?(WandererApp.Map.get_map!(target.map_id).systems, @system_b)
      assert [%{text: "Scout note"}] = Api.MapSystemComment.by_system_id!(target_a.id)

      assert [
               %{
                 name: "Home citadel",
                 notes: "Reinforced",
                 end_time: ~U[2026-12-19 12:00:00.000000Z]
               }
             ] =
               Api.MapSystemStructure.by_system_id!(target_b.id)

      assert {:ok, map_state} = WandererApp.Map.get_map_state(target.map_id)
      assert map_state.map_opts[:layout] == "top_to_bottom"
      assert map_state.map_opts[:show_temp_system_name]

      assert {:ok, stats} =
               import_map(target.map_id, document, target.user_id, target.character_id,
                 overwrite_existing: true
               )

      assert Enum.all?(stats, fn {_section, count} -> count == 0 end)

      edited =
        document
        |> Map.update!("comments", fn [comment] ->
          [Map.put(comment, "text", "Updated scout note")]
        end)
        |> Map.update!("structures", fn [structure] ->
          [Map.put(structure, "notes", "Repaired")]
        end)
        |> Map.update!("connections", fn [connection] ->
          [Map.put(connection, "mass_status", 2)]
        end)
        |> Map.update!("signatures", fn [signature] -> [Map.put(signature, "deleted", true)] end)

      assert {:ok, %{comments: 1, structures: 1, connections: 1, signatures: 1}} =
               import_map(target.map_id, edited, target.user_id, target.character_id,
                 overwrite_existing: true
               )

      assert [%{text: "Updated scout note"}] = Api.MapSystemComment.by_system_id!(target_a.id)
      assert [%{notes: "Repaired"}] = Api.MapSystemStructure.by_system_id!(target_b.id)
      assert [%{deleted: true}] = MapSystemSignature.by_system_id_all!(target_a.id)

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "visibility and section filters apply on both export and import" do
      source = start_test_map()
      target = start_test_map()
      seed_source_map(source)

      b =
        Enum.find(
          Api.MapSystem.read_all_by_map!(%{map_id: source.map_id}),
          &(&1.solar_system_id == @system_b)
        )

      Api.MapSystem.update_visible!(b, %{visible: false})

      {:ok, visible} =
        Transfer.export(source.map_id,
          system_visibility: "visible",
          include_system_metadata: false,
          include_signatures: false
        )

      assert [%{"solar_system_id" => @system_a}] = visible["systems"]
      refute Map.has_key?(hd(visible["systems"]), "custom_name")
      assert visible["signatures"] == []
      assert visible["connections"] == []
      {:ok, all} = Transfer.export(source.map_id)

      assert {:ok, %{systems: 1, signatures: 0, connections: 0}} =
               import_map(target.map_id, all, target.user_id, target.character_id,
                 system_visibility: "invisible",
                 include_system_metadata: false,
                 include_map_settings: false,
                 include_default_settings: false
               )

      assert [%{solar_system_id: @system_b, visible: false}] =
               Api.MapSystem.read_all_by_map!(%{map_id: target.map_id})

      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "existing data is preserved by default and explicit overwrite clears values" do
      source = start_test_map()
      target = start_test_map()
      seed_source_map(source)
      {:ok, document} = Transfer.export(source.map_id)
      {:ok, _} = import_map(target.map_id, document, target.user_id, target.character_id)

      document =
        Map.update!(document, "systems", fn systems ->
          Enum.map(
            systems,
            &Map.merge(&1, %{
              "custom_name" => nil,
              "description" => nil,
              "status" => 0,
              "locked" => false
            })
          )
        end)

      {:ok, _} = import_map(target.map_id, document, target.user_id, target.character_id)

      {:ok, before} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert before.custom_name == "Home"

      {:ok, stats} =
        import_map(target.map_id, document, target.user_id, target.character_id,
          overwrite_existing: true
        )

      assert stats.systems == 1

      {:ok, after_import} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert after_import.custom_name == nil
      assert after_import.description == nil
      assert after_import.status == 0
      refute after_import.locked
      cleanup_test_data(source.map_id)
      cleanup_test_data(target.map_id)
    end

    test "default import fills missing fields on existing systems without replacing populated values" do
      target = start_test_map()

      :ok =
        Server.add_system(
          target.map_id,
          %{solar_system_id: @system_a, coordinates: %{"x" => 100, "y" => 200}},
          target.user_id,
          target.character_id
        )

      Server.update_system_custom_name(target.map_id, %{
        solar_system_id: @system_a,
        custom_name: "Keep this name"
      })

      document = %{
        "version" => 2,
        "systems" => [
          %{
            "solar_system_id" => @system_a,
            "custom_name" => "Imported name",
            "description" => "Imported description",
            "tag" => "A",
            "status" => 3,
            "linked_sig_eve_id" => "ABC-123",
            "position" => %{"x" => 500, "y" => 600}
          }
        ]
      }

      assert {:ok, %{systems: 1}} =
               import_map(target.map_id, document, target.user_id, target.character_id)

      system = Api.MapSystem.read_all_by_map!(%{map_id: target.map_id}) |> hd()
      assert system.custom_name == "Keep this name"
      assert system.description == "Imported description"
      assert system.tag == "A"
      assert system.status == 3
      assert system.linked_sig_eve_id == "ABC-123"
      assert system.position_x == 100 and system.position_y == 200

      assert {:ok, %{systems: 0}} =
               import_map(target.map_id, document, target.user_id, target.character_id)

      cleanup_test_data(target.map_id)
    end

    test "invalid child data rolls back systems and leaves runtime unchanged" do
      target = start_test_map()

      document = %{
        "version" => 2,
        "systems" => [%{"solar_system_id" => @system_a, "name" => "J101101"}],
        "structures" => [%{"solar_system_id" => @system_a, "name" => "Missing required type"}]
      }

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :transfer_failed} =
                 import_map(target.map_id, document, target.user_id, target.character_id)
      end)

      assert Api.MapSystem.read_all_by_map!(%{map_id: target.map_id}) == []
      assert WandererApp.Map.get_map!(target.map_id).systems == %{}
      cleanup_test_data(target.map_id)
    end

    test "legacy settings files and v1 contents files remain importable" do
      target = start_test_map()

      legacy = %{
        "systems" => [
          %{
            "id" => to_string(@system_a),
            "custom_name" => "Legacy",
            "position" => %{"x" => 90, "y" => 80}
          }
        ],
        "connections" => [],
        "hubs" => ["30000142"]
      }

      assert {:ok, %{systems: 1, hubs: 1}} =
               import_map(target.map_id, legacy, target.user_id, target.character_id)

      assert {:ok, %{systems: 0}} =
               import_map(
                 target.map_id,
                 Map.put(legacy, "version", 1),
                 target.user_id,
                 target.character_id
               )

      {:ok, system} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(target.map_id, @system_a)

      assert system.custom_name == "Legacy"
      assert system.position_x == 90
      assert system.position_y == 80
      cleanup_test_data(target.map_id)
    end

    test "malformed configuration and dangling references fail before import" do
      for extra <- [
            %{"map_settings" => %{"options" => "not json"}},
            %{"map_settings" => %{"options" => ~s({"show_temp_system_name":true})}},
            %{"connections" => [%{"source" => @system_a, "target" => @system_b}]},
            %{"signatures" => [%{"solar_system_id" => @system_b, "eve_id" => "ABC-123"}]}
          ] do
        assert {:error, :invalid_document} =
                 Transfer.normalize_document(Map.merge(%{"version" => 2, "systems" => []}, extra))
      end
    end

    test "exports all signatures beyond the resource's default page size" do
      source = start_test_map()
      seed_source_map(source)

      {:ok, system} =
        WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(source.map_id, @system_a)

      for index <- 1..55 do
        MapSystemSignature.create!(%{
          system_id: system.id,
          eve_id: "SIG-#{index}",
          character_eve_id: "90000001",
          name: "Anomaly"
        })
      end

      assert {:ok, document} = Transfer.export(source.map_id)
      assert length(document["signatures"]) == 56
      cleanup_test_data(source.map_id)
    end

    test "an omitted hubs section cannot erase existing hubs during overwrite" do
      target = start_test_map()
      Api.Map.update_hubs!(Api.Map.by_id!(target.map_id), %{hubs: ["30000142"]})

      for document <- [
            %{"version" => 1, "systems" => []},
            %{
              "version" => 2,
              "systems" => [],
              "hubs" => [],
              "options" => %{"include_hubs" => false}
            }
          ] do
        assert {:ok, %{hubs: 0}} =
                 import_map(target.map_id, document, target.user_id, target.character_id,
                   overwrite_existing: true
                 )

        assert Api.Map.by_id!(target.map_id).hubs == ["30000142"]
      end

      cleanup_test_data(target.map_id)
    end
  end

  defp import_map(map_id, document, user_id, character_id, opts \\ []) do
    :ok = Maintenance.enable(map_id)
    result = Transfer.import(map_id, document, user_id, character_id, opts)
    :ok = Maintenance.disable(map_id)
    :ok = wait_for_map_started(map_id)
    refute Maintenance.enabled?(map_id)
    result
  end

  defp seed_source_map(%{map_id: map_id, user_id: user_id, character_id: character_id}) do
    :ok =
      Server.add_system(
        map_id,
        %{solar_system_id: @system_a, coordinates: %{"x" => 120, "y" => 240}},
        user_id,
        character_id
      )

    :ok =
      Server.add_system(
        map_id,
        %{solar_system_id: @system_b, coordinates: %{"x" => 300, "y" => 240}},
        user_id,
        character_id
      )

    assert wait_for_system_on_map(map_id, @system_a)
    assert wait_for_system_on_map(map_id, @system_b)

    Server.update_system_custom_name(map_id, %{solar_system_id: @system_a, custom_name: "Home"})

    Server.update_system_description(map_id, %{solar_system_id: @system_a, description: "staging"})

    Server.update_system_tag(map_id, %{solar_system_id: @system_a, tag: "A"})
    Server.update_system_status(map_id, %{solar_system_id: @system_a, status: 1})

    Server.update_system_temporary_name(map_id, %{
      solar_system_id: @system_a,
      temporary_name: "HS-1"
    })

    :ok =
      Server.add_connection(
        map_id,
        %{
          solar_system_source_id: @system_a,
          solar_system_target_id: @system_b,
          character_id: character_id
        }
      )

    {:ok, system} = WandererApp.MapSystemRepo.get_by_map_and_solar_system_id(map_id, @system_a)

    {:ok, _} =
      MapSystemSignature.create(%{
        system_id: system.id,
        eve_id: "ABC-123",
        character_eve_id: "90000001",
        name: "Wormhole",
        kind: "cosmic_signature",
        group: "Wormhole"
      })

    :ok
  end

  defp system_visible?(map_id, solar_system_id) do
    case WandererApp.MapSystemRepo.get_visible_by_map(map_id) do
      {:ok, systems} -> Enum.any?(systems, &(&1.solar_system_id == solar_system_id))
      _ -> false
    end
  end

  defp start_test_map do
    setup_ddrt_mocks()

    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    map = insert(:map, %{owner_id: character.id})

    :ok = ensure_map_started(map.id)

    %{map_id: map.id, user_id: user.id, character_id: character.id}
  end

  defp setup_transfer_test_systems do
    setup_system_static_info_cache(%{
      @system_a => %{
        solar_system_id: @system_a,
        solar_system_name: "J101101",
        solar_system_name_lc: "j101101",
        region_id: 11_000_001,
        constellation_id: 21_000_001,
        region_name: "A-R00001",
        constellation_name: "A-C00001",
        system_class: 1,
        security: "-1.0"
      },
      @system_b => %{
        solar_system_id: @system_b,
        solar_system_name: "J101102",
        solar_system_name_lc: "j101102",
        region_id: 11_000_001,
        constellation_id: 21_000_001,
        region_name: "A-R00001",
        constellation_name: "A-C00001",
        system_class: 2,
        security: "-1.0"
      }
    })
  end
end

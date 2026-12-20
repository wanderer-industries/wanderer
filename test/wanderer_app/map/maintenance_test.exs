defmodule WandererApp.Map.MaintenanceTest do
  use WandererApp.DataCase, async: false
  require Ash.Query

  alias WandererApp.Api
  alias WandererApp.Map.Maintenance
  alias WandererAppWeb.MapEventHandler
  alias WandererAppWeb.Plugs.CheckMapMaintenance

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    map = insert(:map, %{owner_id: character.id})
    system = insert(:map_system, %{map_id: map.id, solar_system_id: 30_000_142})

    on_exit(fn ->
      Cachex.del(:map_maintenance_cache, map.id)
      Cachex.del(:map_cache, map.id)
      Cachex.del(:map_state_cache, map.id)
    end)

    %{map: map, system: system, user: user, character: character}
  end

  test "enable clears graph and scoped runtime keys, while late writes stay blocked", %{map: map} do
    Cachex.put(:map_cache, map.id, %{systems: %{1 => :system}, connections: %{}})
    WandererApp.Cache.put("map_#{map.id}:system:test", :old)
    WandererApp.Cache.put("rtree:rtree_#{map.id}:grid", %{1 => :old})
    WandererApp.Cache.put("unrelated:test", :keep)
    assert :ok = Maintenance.enable(map.id)
    assert Maintenance.enabled?(map.id)
    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
    assert nil == WandererApp.Cache.get("map_#{map.id}:system:test")
    assert nil == WandererApp.Cache.get("rtree:rtree_#{map.id}:grid")
    assert :keep == WandererApp.Cache.get("unrelated:test")

    assert {:error, :maintenance} = WandererApp.Map.update_map(map.id, %{systems: %{1 => :late}})

    assert {:error, :maintenance} =
             WandererApp.Cache.put("rtree:rtree_#{map.id}:grid", %{1 => :late})

    assert {:error, :maintenance} = WandererApp.Map.get_map_state(map.id)
    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
  end

  test "direct database updates and deletes cannot bypass maintenance", %{
    map: map,
    system: system
  } do
    assert :ok = Maintenance.enable(map.id)
    assert {:error, _} = Api.MapSystem.update_visible(system, %{visible: false})
    assert {:error, _} = Api.MapSystem.destroy(system)
    assert Api.MapSystem.by_id!(system.id).visible
  end

  test "only the import process can write data and it cannot resume the map mid-import", %{
    map: map,
    system: system
  } do
    assert :ok = Maintenance.enable(map.id)

    assert :changed =
             Maintenance.with_import(map.id, fn ->
               assert Maintenance.importing?(map.id)
               assert {:error, :busy} = Maintenance.disable(map.id)
               assert {:ok, _} = Api.MapSystem.update_visible(system, %{visible: false})
               :changed
             end)

    refute Api.MapSystem.by_id!(system.id).visible
    refute Maintenance.importing?(map.id)
    assert Maintenance.enabled?(map.id)
    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
  end

  test "an import is rejected outside maintenance", %{map: map, user: user, character: character} do
    assert {:error, :maintenance_required} =
             WandererApp.Map.Operations.Transfer.import(
               map.id,
               %{"version" => 2, "systems" => []},
               user.id,
               character.id
             )
  end

  test "resume reloads the graph from the database and rejects old async results", %{
    map: map,
    system: system
  } do
    WandererApp.MapTestHelpers.setup_ddrt_mocks()
    parent = self()

    delayed =
      Task.async(
        Maintenance.capture(map.id, fn ->
          send(parent, :old_operation_started)

          receive do
            :finish_old_operation ->
              {WandererApp.Map.update_map(map.id, %{systems: %{1 => :obsolete}}),
               Api.MapSystem.destroy(system)}
          end
        end)
      )

    assert_receive :old_operation_started

    old_write =
      Maintenance.capture(map.id, fn ->
        WandererApp.Map.update_map(map.id, %{systems: %{1 => :obsolete}})
      end)

    old_delete = Maintenance.capture(map.id, fn -> Api.MapSystem.destroy(system) end)
    assert :ok = Maintenance.enable(map.id)

    assert :ok =
             Maintenance.with_import(map.id, fn ->
               assert {:ok, _} = Api.MapSystem.update_name(system, %{name: "Imported system"})
               :ok
             end)

    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
    assert :ok = Maintenance.disable(map.id)
    assert :ok = WandererApp.MapTestHelpers.wait_for_map_started(map.id)
    refute Maintenance.enabled?(map.id)
    assert {:ok, graph} = WandererApp.Map.get_map(map.id)
    assert graph.systems[system.solar_system_id].name == "Imported system"
    send(delayed.pid, :finish_old_operation)
    assert {{:error, :maintenance}, {:error, _}} = Task.await(delayed)
    socket = Phoenix.Component.assign(%Phoenix.LiveView.Socket{}, %{map_id: map.id})

    assert ^socket =
             MapEventHandler.handle_event(socket, %{
               event: :systems_removed,
               payload: [system.solar_system_id],
               generation: 0
             })

    assert {:error, :maintenance} = old_write.()
    assert {:error, :maintenance} = old_delete.()
    assert Api.MapSystem.by_id!(system.id).name == "Imported system"
    assert :ok = WandererApp.Map.MapPoolDynamicSupervisor.stop_map(map.id)
    WandererApp.MapTestHelpers.cleanup_test_data(map.id)
  end

  test "maintenance begins after an atomic write finishes, then rejects the next write" do
    # A separate ID avoids the shared lock held by this test's sandbox fixture transaction.
    map = %{id: Ecto.UUID.generate()}
    on_exit(fn -> Cachex.del(:map_maintenance_cache, map.id) end)
    parent = self()

    writer =
      Task.async(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          Maintenance.database_write(map.id, fn ->
            send(parent, {:write_started, self()})

            receive do
              :finish_write -> :written
            end
          end)
        end)
      end)

    assert_receive {:write_started, writer_pid}

    pauser =
      Task.async(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
          result = Maintenance.enable(map.id)
          send(parent, :maintenance_enabled)
          result
        end)
      end)

    refute_receive :maintenance_enabled, 50
    refute Maintenance.enabled?(map.id)
    send(writer_pid, :finish_write)
    assert :written = Task.await(writer)
    assert :ok = Task.await(pauser)
    assert Maintenance.enabled?(map.id)

    assert {:error, _} =
             Maintenance.database_write(map.id, fn -> flunk("late write executed") end)
  end

  test "bulk operations cannot delete paused map records", %{map: map, system: system} do
    assert :ok = Maintenance.enable(map.id)
    result = Ash.bulk_destroy([system], :destroy, %{}, return_errors?: true, authorize?: false)
    assert result.status != :success
    assert Api.MapSystem.by_id!(system.id).id == system.id

    query =
      Api.MapSystem
      |> Ash.Query.for_read(:read_all_by_map, %{map_id: map.id})
      |> Ash.Query.select([])

    streamed =
      Ash.bulk_destroy(query, :destroy, %{},
        strategy: [:stream],
        return_errors?: true,
        authorize?: false
      )

    assert streamed.status != :success
    assert Repo.get(Api.MapSystem, system.id).id == system.id
  end

  test "connection deletion works normally and is blocked while paused", %{map: map} do
    connection = insert(:map_connection, %{map_id: map.id})
    assert :ok = Api.MapConnection.destroy(connection)
    connection = insert(:map_connection, %{map_id: map.id})
    assert :ok = Maintenance.enable(map.id)
    assert {:error, _} = Api.MapConnection.destroy(connection)
    assert Repo.get(Api.MapConnection, connection.id).id == connection.id
  end

  test "JSON API connection deletion remains available on an active map", %{map: map} do
    connection = insert(:map_connection, %{map_id: map.id})

    conn =
      Phoenix.ConnTest.build_conn()
      |> Plug.Conn.put_req_header("authorization", "Bearer #{map.public_api_key}")
      |> Plug.Conn.put_req_header("accept", "application/vnd.api+json")
      |> Phoenix.ConnTest.dispatch(
        WandererAppWeb.Endpoint,
        :delete,
        "/api/v1/map_connections/#{connection.id}",
        nil
      )

    assert conn.status == 200
    assert Jason.decode!(conn.resp_body)["data"]["id"] == connection.id
    assert Repo.get(Api.MapConnection, connection.id) == nil
  end

  test "bulk cache writes cannot recreate paused map entries", %{map: map} do
    assert :ok = Maintenance.enable(map.id)

    assert :ok =
             WandererApp.Cache.put_all([
               {"map_#{map.id}:late", :blocked},
               {"maintenance-test:unscoped", :allowed}
             ])

    assert nil == WandererApp.Cache.get("map_#{map.id}:late")
    assert :allowed == WandererApp.Cache.get("maintenance-test:unscoped")
  end

  test "late external events cannot recreate the history buffer", %{map: map} do
    unless Process.whereis(WandererApp.ExternalEvents.MapEventRelay),
      do: start_supervised!({WandererApp.ExternalEvents.MapEventRelay, []})

    event = WandererApp.ExternalEvents.Event.new(map.id, :add_system, %{id: 1})
    assert :ok = Maintenance.enable(map.id)
    assert :ok = GenServer.call(WandererApp.ExternalEvents.MapEventRelay, {:deliver_event, event})

    assert {:ok, []} =
             WandererApp.ExternalEvents.MapEventRelay.get_events_since_ulid(map.id, event.id)
  end

  test "HTTP routers reject legacy, JSON API and SSE requests while paused", %{map: map} do
    sse_config = Application.get_env(:wanderer_app, :sse, [])
    Application.put_env(:wanderer_app, :sse, Keyword.put(sse_config, :enabled, true))
    on_exit(fn -> Application.put_env(:wanderer_app, :sse, sse_config) end)
    assert :ok = Maintenance.enable(map.id)

    for {path, accept} <- [
          {"/api/maps/#{map.id}/systems", "application/json"},
          {"/api/v1/map_systems", "application/vnd.api+json"},
          {"/api/maps/#{map.id}/events/stream", "text/event-stream"}
        ] do
      conn =
        Phoenix.ConnTest.build_conn()
        |> Plug.Conn.put_req_header("authorization", "Bearer #{map.public_api_key}")
        |> Plug.Conn.put_req_header("accept", accept)
        |> Phoenix.ConnTest.dispatch(WandererAppWeb.Endpoint, :get, path, nil)

      assert conn.status == 503
      assert hd(Jason.decode!(conn.resp_body)["errors"])["code"] == "map_maintenance"
    end
  end

  test "a failed import rolls back and leaves maintenance enabled", %{
    map: map,
    user: user,
    character: character
  } do
    assert :ok = Maintenance.enable(map.id)

    assert {:error, _} =
             WandererApp.Map.Operations.Transfer.import(
               map.id,
               %{"version" => 999},
               user.id,
               character.id
             )

    assert Maintenance.enabled?(map.id)
    refute Maintenance.busy?(map.id)
  end

  test "child records are protected through their parent system", %{map: map, system: system} do
    signature = insert(:map_system_signature, %{system_id: system.id})
    assert :ok = Maintenance.enable(map.id)
    assert {:error, _} = Ash.update(signature, %{name: "late edit"})
  end

  test "API requests return 503, including a response that was prepared before maintenance", %{
    map: map
  } do
    conn = Plug.Test.conn(:get, "/api/maps/test/systems") |> Plug.Conn.assign(:map_id, map.id)
    pending = CheckMapMaintenance.call(conn, [])
    assert :ok = Maintenance.enable(map.id)
    rejected = CheckMapMaintenance.call(conn, [])
    assert rejected.status == 503 and rejected.halted
    assert hd(Jason.decode!(rejected.resp_body)["errors"])["code"] == "map_maintenance"
    sent = Plug.Conn.send_resp(pending, 200, "old data")
    assert sent.status == 503
  end

  test "websocket mutations are rejected and init contains maintenance only", %{map: map} do
    assert :ok = Maintenance.enable(map.id)

    socket =
      Phoenix.Component.assign(%Phoenix.LiveView.Socket{}, %{
        map_id: map.id,
        is_version_valid?: true
      })

    assert {:reply, %{error: "map_maintenance"}, ^socket} =
             MapEventHandler.handle_ui_event("delete_systems", ["30000142"], socket)

    initialized =
      MapEventHandler.push_map_event(socket, "init", %{systems: [:old], connections: [:old]})

    assert [["map_event", %{type: "init", body: %{maintenance: %{enabled: true}}}]] =
             initialized.private.live_temp[:push_events]

    assert ^socket = MapEventHandler.push_map_event(socket, "remove_systems", [30_000_142])
  end

  test "map startup requests are blocked while paused", %{map: map} do
    assert :ok = Maintenance.enable(map.id)
    assert {:error, :maintenance} = WandererApp.Map.Manager.start_map(map.id)
    assert {:error, :maintenance} = WandererApp.Map.MapPoolDynamicSupervisor.start_map(map.id)
  end

  test "a normal map still accepts writes and another map can be paused", %{
    map: map,
    system: system
  } do
    other = insert(:map)
    assert :ok = Maintenance.enable(other.id)
    assert {:ok, _} = Api.MapSystem.update_visible(system, %{visible: false})
    refute Maintenance.enabled?(map.id)
    Cachex.del(:map_maintenance_cache, other.id)
  end
end

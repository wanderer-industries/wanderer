defmodule WandererAppWeb.MapMaintenanceAPIControllerTest do
  use WandererApp.DataCase, async: false

  alias WandererApp.{Api, Map.Maintenance}
  alias WandererApp.MapTestHelpers

  @system_id 30_000_142
  @document %{
    "version" => 2,
    "systems" => [%{"solar_system_id" => @system_id, "position" => %{"x" => 100, "y" => 200}}]
  }

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    map = insert(:map, %{owner_id: character.id})
    MapTestHelpers.setup_ddrt_mocks()
    MapTestHelpers.setup_system_static_info_cache()
    insert(:solar_system, %{solar_system_id: @system_id, solar_system_name: "Jita"})

    on_exit(fn ->
      Cachex.del(:map_maintenance_cache, map.id)
      Cachex.del(:map_cache, map.id)
      Cachex.del(:map_state_cache, map.id)
    end)

    %{map: map}
  end

  test "status works for an unopened map by ID and slug without starting it", %{map: map} do
    for identifier <- [map.id, map.slug] do
      conn = request(map, :get, "/maintenance", identifier: identifier)
      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "data" => %{"enabled" => false, "busy" => false, "phase" => "active"}
             }
    end

    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
  end

  test "explicit maintenance surrounds import and DELETE returns only after reload", %{map: map} do
    first = request(map, :post, "/import", params: %{"data" => @document})
    assert first.status == 409

    assert Jason.decode!(first.resp_body) == %{
             "code" => "maintenance_required",
             "error" => "Enable maintenance mode before importing map data."
           }

    refute Maintenance.enabled?(map.id)
    assert Api.MapSystem.read_all_by_map!(%{map_id: map.id}) == []

    assert request(map, :put, "/maintenance").status == 200

    assert data(request(map, :get, "/maintenance")) == %{
             "enabled" => true,
             "busy" => false,
             "phase" => "paused"
           }

    generation = Maintenance.generation(map.id)
    assert request(map, :put, "/maintenance").status == 200
    assert Maintenance.generation(map.id) == generation
    assert request(map, :get, "/systems").status == 503

    imported = request(map, :post, "/import", params: %{"data" => @document})
    assert imported.status == 200
    assert data(imported)["systems"] == 1
    assert Maintenance.enabled?(map.id)

    resumed = request(map, :delete, "/maintenance")
    assert resumed.status == 200
    assert data(resumed) == %{"enabled" => false, "busy" => false, "phase" => "active"}
    assert WandererApp.Cache.get("map_#{map.id}:started") == true
    assert request(map, :get, "/systems").status == 200

    assert [%{solar_system_id: @system_id, position_x: 100, position_y: 200}] =
             Api.MapSystem.read_all_by_map!(%{map_id: map.id})

    generation = Maintenance.generation(map.id)
    assert request(map, :delete, "/maintenance").status == 200
    assert Maintenance.generation(map.id) == generation
    assert :ok = WandererApp.Map.MapPoolDynamicSupervisor.stop_map(map.id)
  end

  test "invalid and rolled-back imports leave maintenance enabled", %{map: map} do
    assert request(map, :put, "/maintenance").status == 200
    invalid = request(map, :post, "/import", params: %{"data" => %{"version" => 999}})
    assert invalid.status == 400
    assert Maintenance.enabled?(map.id)

    document = Map.update!(@document, "systems", &(&1 ++ [%{"solar_system_id" => 99_999_999}]))
    failed = request(map, :post, "/import", params: %{"data" => document})
    assert failed.status == 500
    assert Maintenance.enabled?(map.id)
    refute Maintenance.busy?(map.id)
    assert Api.MapSystem.read_all_by_map!(%{map_id: map.id}) == []
  end

  test "status remains available during import and toggles return conflict", %{map: map} do
    assert request(map, :put, "/maintenance").status == 200
    parent = self()

    importer =
      Task.async(fn ->
        Maintenance.with_import(map.id, fn ->
          send(parent, :import_started)

          receive do
            :finish -> :ok
          end
        end)
      end)

    assert_receive :import_started
    assert data(request(map, :get, "/maintenance"))["busy"] == true

    for method <- [:put, :delete] do
      conn = request(map, method, "/maintenance")
      assert conn.status == 409
      assert Jason.decode!(conn.resp_body)["code"] == "maintenance_busy"
    end

    assert request(map, :post, "/import", params: %{"data" => @document}).status == 409
    send(importer.pid, :finish)
    assert :ok = Task.await(importer)
    assert Maintenance.enabled?(map.id)
  end

  test "DELETE waits for asynchronous initialization instead of returning early", %{map: map} do
    assert request(map, :put, "/maintenance").status == 200
    parent = self()

    Mox.stub(Test.DDRTMock, :init_tree, fn _name, _opts ->
      send(parent, {:reload_started, self()})

      receive do
        :finish_reload -> :ok
      end
    end)

    caller =
      Task.async(fn ->
        conn = request(map, :delete, "/maintenance")
        send(parent, :response_sent)
        conn
      end)

    assert_receive {:reload_started, loader}, 5_000
    assert data(request(map, :get, "/maintenance"))["phase"] == "starting"
    refute_receive :response_sent, 50
    send(loader, :finish_reload)
    assert Task.await(caller).status == 200
    refute Maintenance.enabled?(map.id)
    assert :ok = WandererApp.Map.MapPoolDynamicSupervisor.stop_map(map.id)
  end

  test "a reload failure is reported instead of a successful DELETE", %{map: map} do
    assert request(map, :put, "/maintenance").status == 200
    Mox.stub(Test.DDRTMock, :init_tree, fn _name, _opts -> raise "simulated reload failure" end)

    conn = request(map, :delete, "/maintenance")
    assert conn.status == 503
    assert Jason.decode!(conn.resp_body)["code"] == "maintenance_transition_failed"
    assert Maintenance.enabled?(map.id)
    refute Maintenance.busy?(map.id)
  end

  test "all maintenance operations require a valid API key", %{map: map} do
    for paused? <- [false, true] do
      if paused?, do: Maintenance.enable(map.id)

      for method <- [:get, :put, :delete] do
        assert request(map, method, "/maintenance", token: nil).status == 401
        assert request(map, method, "/maintenance", token: "invalid").status == 401
        assert Maintenance.enabled?(map.id) == paused?
      end
    end
  end

  test "an unknown map returns 404 for every maintenance operation", %{map: map} do
    for method <- [:get, :put, :delete] do
      assert request(map, method, "/maintenance", identifier: Ecto.UUID.generate()).status == 404
    end
  end

  test "maintenance endpoints retain subscription checks in both modes", %{map: map} do
    previous = Application.fetch_env(:wanderer_app, :map_subscriptions_enabled)

    try do
      Application.put_env(:wanderer_app, :map_subscriptions_enabled, true)

      for paused? <- [false, true] do
        if paused?, do: Maintenance.enable(map.id)

        for method <- [:get, :put, :delete] do
          conn = request(map, method, "/maintenance")
          assert conn.status == 401
          assert conn.resp_body == "Unauthorized (map subscription not active)"
          assert Maintenance.enabled?(map.id) == paused?
        end
      end
    after
      case previous do
        {:ok, value} -> Application.put_env(:wanderer_app, :map_subscriptions_enabled, value)
        :error -> Application.delete_env(:wanderer_app, :map_subscriptions_enabled)
      end
    end
  end

  defp data(conn), do: Jason.decode!(conn.resp_body)["data"]

  defp request(map, method, suffix, opts \\ []) do
    token = Keyword.get(opts, :token, map.public_api_key)
    identifier = Keyword.get(opts, :identifier, map.id)
    conn = Phoenix.ConnTest.build_conn() |> Plug.Conn.put_req_header("accept", "application/json")

    conn =
      if token, do: Plug.Conn.put_req_header(conn, "authorization", "Bearer #{token}"), else: conn

    Phoenix.ConnTest.dispatch(
      conn,
      WandererAppWeb.Endpoint,
      method,
      "/api/maps/#{identifier}#{suffix}",
      Keyword.get(opts, :params)
    )
  end
end

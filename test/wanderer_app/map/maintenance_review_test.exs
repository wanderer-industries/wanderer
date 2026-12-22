defmodule WandererApp.Map.MaintenanceReviewTest do
  use WandererApp.DataCase, async: false
  alias WandererApp.{Map.Maintenance, Map.RuntimeWrites}

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    map = insert(:map, %{owner_id: character.id})

    on_exit(fn ->
      Cachex.del(:map_maintenance_cache, map.id)
      Cachex.del(:map_cache, map.id)
      Cachex.del(:map_state_cache, map.id)
    end)

    %{map: map, character: character}
  end

  for phase <- [:stopping, :starting] do
    test "a dead #{phase} owner does not leave the map permanently busy", %{map: map} do
      {pid, ref} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

      Cachex.put!(:map_maintenance_cache, map.id, %{
        enabled: true,
        phase: unquote(phase),
        transition: pid,
        importer: nil,
        generation: 1
      })

      refute Maintenance.busy?(map.id)
      assert :ok = Maintenance.enable(map.id)
      assert Maintenance.status(map.id).phase == :paused
      WandererApp.MapTestHelpers.setup_ddrt_mocks()
      assert :ok = Maintenance.disable(map.id)
      assert :ok = WandererApp.MapTestHelpers.wait_for_map_started(map.id)
      refute Maintenance.enabled?(map.id)
      assert :ok = WandererApp.Map.MapPoolDynamicSupervisor.stop_map(map.id)
    end
  end

  test "writers on the same active map do not block one another", %{map: map} do
    parent = self()

    first =
      Task.async(fn ->
        Maintenance.runtime_write(map.id, fn ->
          send(parent, :writer_entered)

          receive do
            :finish -> :finished
          end
        end)
      end)

    assert_receive :writer_entered
    second = Task.async(fn -> Maintenance.runtime_write(map.id, fn -> :concurrent end) end)
    assert :concurrent = Task.await(second, 1000)
    send(first.pid, :finish)
    assert :finished = Task.await(first)
  end

  test "a dead transition owner notifies open settings and permits retry", %{map: map} do
    parent = self()
    Maintenance.subscribe()
    Phoenix.PubSub.subscribe(WandererApp.PubSub, map.id)

    writer =
      Task.async(fn ->
        Maintenance.runtime_write(map.id, fn ->
          send(parent, :writer_entered)

          receive do
            :finish -> :ok
          end
        end)
      end)

    assert_receive :writer_entered
    {pid, ref} = spawn_monitor(fn -> Maintenance.enable(map.id) end)
    assert_receive %{event: :maintenance, payload: %{enabled: true}}
    assert_receive %{event: :maintenance_status, map_id: map_id} when map_id == map.id
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    assert_receive %{event: :maintenance_status, map_id: map_id} when map_id == map.id
    refute Maintenance.busy?(map.id)
    assert Maintenance.status(map.id).phase == :stop_failed
    send(writer.pid, :finish)
    assert :ok = Task.await(writer)
    assert :ok = Maintenance.enable(map.id)
    assert Maintenance.status(map.id).phase == :paused
  end

  test "a delayed loader cannot finish or cancel a newer transition", %{map: map} do
    state = %{enabled: true, phase: :starting, transition: self(), importer: nil, generation: 1}
    Cachex.put!(:map_maintenance_cache, map.id, state)

    Maintenance.with_runtime(map.id, fn ->
      Cachex.put!(:map_maintenance_cache, map.id, %{state | generation: 2})
      assert :ok = Maintenance.resumed(map.id)
      assert Maintenance.enabled?(map.id)
      assert :ok = Maintenance.resume_failed(map.id, 1)
      assert Maintenance.status(map.id).phase == :starting
    end)
  end

  test "a killed writer does not leave the runtime drain stuck", %{map: map} do
    parent = self()

    {pid, ref} =
      spawn_monitor(fn ->
        RuntimeWrites.run(map.id, fn -> true end, fn ->
          send(parent, :writer_entered)

          receive do
            :finish -> :ok
          end
        end)
      end)

    assert_receive :writer_entered
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    assert :ok = RuntimeWrites.drain(map.id, 100)
  end

  test "unloading waits only for the already registered cache commit", %{map: map} do
    parent = self()
    Phoenix.PubSub.subscribe(WandererApp.PubSub, map.id)

    writer =
      Task.async(fn ->
        Maintenance.runtime_write(map.id, fn ->
          send(parent, :writer_entered)

          receive do
            :finish -> Cachex.put(:map_cache, map.id, %{systems: %{1 => :old}})
          end
        end)
      end)

    assert_receive :writer_entered

    pauser =
      Task.async(fn ->
        result = Maintenance.enable(map.id)
        send(parent, :pause_completed)
        result
      end)

    assert_receive %{event: :maintenance, payload: %{enabled: true}}
    refute_receive :pause_completed, 30
    send(writer.pid, :finish)
    assert {:ok, _} = Task.await(writer)
    assert :ok = Task.await(pauser)
    assert {:ok, nil} = Cachex.get(:map_cache, map.id)
  end

  test "API import works while active and while manually paused", %{map: map} do
    WandererApp.MapTestHelpers.setup_ddrt_mocks()
    document = %{"version" => 2, "systems" => []}
    import = fn -> request(map, :post, "/import", %{"data" => document}) end
    first = import.()

    assert first.status == 200,
           inspect(
             {first.resp_body, Map.take(first.private, [:phoenix_controller, :phoenix_action])}
           )

    assert :ok = WandererApp.MapTestHelpers.wait_for_map_started(map.id)
    refute Maintenance.enabled?(map.id)
    assert request(map, :get, "/systems", nil).status == 200
    assert :ok = Maintenance.enable(map.id)
    assert import.().status == 200
    assert Maintenance.enabled?(map.id)
    assert request(map, :get, "/systems", nil).status == 503
  end

  test "invalid API imports do not toggle maintenance", %{map: map} do
    conn = request(map, :post, "/import", %{"data" => %{"version" => 999}})
    assert conn.status == 400
    refute Maintenance.enabled?(map.id)
  end

  test "a concurrent import receives a conflict", %{map: map} do
    parent = self()
    assert :ok = Maintenance.enable(map.id)

    task =
      Task.async(fn ->
        Maintenance.with_import(map.id, fn ->
          send(parent, :import_entered)

          receive do
            :finish -> :ok
          end
        end)
      end)

    assert_receive :import_entered
    conn = request(map, :post, "/import", %{"data" => %{"version" => 2, "systems" => []}})

    assert conn.status == 409,
           inspect(
             {conn.resp_body, Map.take(conn.private, [:phoenix_controller, :phoenix_action])}
           )

    send(task.pid, :finish)
    assert :ok = Task.await(task)
  end

  test "a failed asynchronous startup returns to a recoverable paused state" do
    map_id = Ecto.UUID.generate()

    Cachex.put!(:map_maintenance_cache, map_id, %{
      enabled: true,
      phase: :paused,
      transition: nil,
      importer: nil,
      generation: 1
    })

    on_exit(fn -> Cachex.del(:map_maintenance_cache, map_id) end)
    assert :ok = Maintenance.disable(map_id)
    for _ <- 1..100, Maintenance.busy?(map_id), do: Process.sleep(10)
    refute Maintenance.busy?(map_id)
    assert Maintenance.enabled?(map_id)
    assert Maintenance.status(map_id).phase == :paused
  end

  defp request(map, method, suffix, params) do
    Phoenix.ConnTest.build_conn()
    |> Plug.Conn.put_req_header("authorization", "Bearer #{map.public_api_key}")
    |> Plug.Conn.put_req_header("accept", "application/json")
    |> Phoenix.ConnTest.dispatch(
      WandererAppWeb.Endpoint,
      method,
      "/api/maps/#{map.id}#{suffix}",
      params
    )
  end
end

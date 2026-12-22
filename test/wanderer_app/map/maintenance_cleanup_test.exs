defmodule WandererApp.Map.MaintenanceCleanupTest do
  use WandererApp.DataCase, async: false
  alias WandererApp.{Api, Map.Maintenance}

  setup do
    user = insert(:user)
    character = insert(:character, %{user_id: user.id})
    active = insert(:map, %{owner_id: character.id})
    paused = insert(:map, %{owner_id: character.id})
    active_system = insert(:map_system, %{map_id: active.id, solar_system_id: 30_000_142})
    paused_system = insert(:map_system, %{map_id: paused.id, solar_system_id: 30_000_144})
    on_exit(fn -> Cachex.del(:map_maintenance_cache, paused.id) end)

    %{
      active: active,
      paused: paused,
      active_system: active_system,
      paused_system: paused_system,
      character: character
    }
  end

  test "ping cleanup skips the paused map and still handles expired and orphaned active pings",
       context do
    create_ping = fn map, system ->
      Api.MapPing.new!(%{
        map_id: map.id,
        system_id: system.id,
        character_id: context.character.id,
        type: 0
      })
    end

    paused = create_ping.(context.paused, context.paused_system)
    expired = create_ping.(context.active, context.active_system)
    orphaned = create_ping.(context.active, context.active_system)
    old = DateTime.utc_now() |> DateTime.add(-7200) |> DateTime.truncate(:second)

    from(p in Api.MapPing, where: p.id in ^[paused.id, expired.id])
    |> Repo.update_all(set: [inserted_at: old])

    Api.MapSystem.update_visible!(context.active_system, %{visible: false})
    assert :ok = Maintenance.enable(context.paused.id)
    assert {:noreply, %{}} = WandererApp.Map.Manager.handle_info(:cleanup_pings, %{})
    assert Repo.get(Api.MapPing, paused.id)
    refute Repo.get(Api.MapPing, expired.id)
    refute Repo.get(Api.MapPing, orphaned.id)
  end

  test "signature and passage cleanup continues for active maps", context do
    paused_sig = insert(:map_system_signature, %{system_id: context.paused_system.id})
    active_sig = insert(:map_system_signature, %{system_id: context.active_system.id})

    passage = fn map ->
      Api.MapChainPassages.new!(%{
        map_id: map.id,
        character_id: context.character.id,
        solar_system_source_id: 30_000_142,
        solar_system_target_id: 30_000_144,
        mass: 1
      })
    end

    paused_passage = passage.(context.paused)
    active_passage = passage.(context.active)
    old = DateTime.utc_now() |> DateTime.add(-30 * 86400) |> DateTime.truncate(:second)

    from(s in Api.MapSystemSignature, where: s.id in ^[paused_sig.id, active_sig.id])
    |> Repo.update_all(set: [updated_at: old])

    from(p in Api.MapChainPassages, where: p.id in ^[paused_passage.id, active_passage.id])
    |> Repo.update_all(set: [updated_at: old])

    assert :ok = Maintenance.enable(context.paused.id)

    paused_ids = Maintenance.paused_map_ids()
    assert context.paused.id in paused_ids

    logs =
      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = WandererApp.Map.GarbageCollector.cleanup_system_signatures()
        assert :ok = WandererApp.Map.GarbageCollector.cleanup_chain_passages()
      end)

    refute logs =~ "Map cleanup skipped"
    assert Repo.get(Api.MapSystemSignature, paused_sig.id)
    refute Repo.get(Api.MapSystemSignature, active_sig.id)
    assert Repo.get_by(Api.MapChainPassages, id: paused_passage.id)
    refute Repo.get_by(Api.MapChainPassages, id: active_passage.id)
  end
end

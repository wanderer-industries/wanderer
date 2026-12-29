defmodule WandererApp.Map.GarbageCollector do
  @moduledoc """
  Manager map subscription plans
  """

  require Logger
  require Ash.Query
  import Ecto.Query, only: [from: 2]

  @logger Application.compile_env(:wanderer_app, :logger)
  @one_week_seconds 7 * 24 * 60 * 60
  @two_weeks_seconds 14 * 24 * 60 * 60

  def cleanup_chain_passages() do
    Logger.info("Start cleanup old map chain passages...")
    paused = WandererApp.Map.Maintenance.paused_map_ids()

    WandererApp.Api.MapChainPassages
    |> Ash.Query.filter(updated_at: [less_than: get_cutoff_time(@one_week_seconds)])
    |> Ash.Query.filter(is_nil(map_id) or map_id not in ^paused)
    |> cleanup_records()

    @logger.info(fn -> "All map chain passages processed" end)

    :ok
  end

  def cleanup_system_signatures() do
    Logger.info("Start cleanup old map system signatures...")
    paused = WandererApp.Map.Maintenance.paused_map_ids()
    # The primary system read is token-scoped, so relation filters without an actor
    # cannot identify paused parents. This internal cleanup reads their IDs directly.
    paused_systems =
      WandererApp.Repo.all(
        from s in WandererApp.Api.MapSystem, where: s.map_id in ^paused, select: s.id
      )

    WandererApp.Api.MapSystemSignature
    |> Ash.Query.filter(updated_at: [less_than: get_cutoff_time(@two_weeks_seconds)])
    |> Ash.Query.filter(is_nil(system_id) or system_id not in ^paused_systems)
    |> cleanup_records()

    @logger.info(fn -> "All map system signatures processed" end)

    :ok
  end

  defp get_cutoff_time(seconds), do: DateTime.utc_now() |> DateTime.add(-seconds, :second)

  defp cleanup_records(query) do
    result =
      Ash.bulk_destroy(query, :destroy, %{},
        batch_size: 100,
        stream_batch_size: 100,
        strategy: [:stream],
        allow_stream_with: :full_read,
        return_errors?: true,
        stop_on_error?: false
      )

    if result.error_count > 0,
      do:
        Logger.warning(
          "Map cleanup skipped #{result.error_count} records: #{inspect(result.errors)}"
        )

    :ok
  end
end

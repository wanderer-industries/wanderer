defmodule WandererApp.Map.Server.SettingsImpl do
  @moduledoc false

  def handle_map_settings_updated(map_id, map_update) do
    WandererApp.Map.Maintenance.with_operation(map_id, fn ->
      with {:ok, record} <- WandererApp.MapRepo.get(map_id) do
        # A delayed pre-maintenance message must not replace imported DB values.
        refresh_map_settings(map_id, Map.take(record, Map.keys(map_update)))
      end
    end)
  end

  defp refresh_map_settings(map_id, map_update) do
    WandererApp.Map.update_map(map_id, map_update)

    case WandererApp.Map.get_map_state(map_id, false) do
      {:ok, %{map: map}} when not is_nil(map) ->
        WandererApp.Map.update_map_state(map_id, %{map: Map.merge(map, map_update)})

      _ ->
        :ok
    end
  end
end

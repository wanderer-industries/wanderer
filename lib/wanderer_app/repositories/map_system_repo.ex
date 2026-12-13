defmodule WandererApp.MapSystemRepo do
  use WandererApp, :repository

  alias WandererApp.Repositories.MapContextHelper

  def create(system) do
    context = MapContextHelper.build_context(system)
    WandererApp.Api.MapSystem.create(system, context)
  end

  def upsert(system) do
    system |> WandererApp.Api.MapSystem.upsert()
  end

  def get_by_map_and_solar_system_id(map_id, solar_system_id) do
    WandererApp.Api.MapSystem.read_by_map_and_solar_system(%{
      map_id: map_id,
      solar_system_id: solar_system_id
    })
    |> case do
      {:ok, system} ->
        {:ok, system}

      _error ->
        {:error, :not_found}
    end
  end

  def get_all_by_map(map_id) do
    WandererApp.Api.MapSystem.read_all_by_map(%{map_id: map_id})
  end

  def get_all_by_maps(map_ids) when is_list(map_ids) do
    # Since there's no bulk query, we need to query each map individually
    map_ids
    |> Enum.flat_map(fn map_id ->
      case get_all_by_map(map_id) do
        {:ok, systems} -> systems
        _ -> []
      end
    end)
    |> Enum.uniq_by(& &1.solar_system_id)
  end

  def get_visible_by_map(map_id) do
    WandererApp.Api.MapSystem.read_visible_by_map(%{map_id: map_id})
  end

  def remove_from_map(map_id, solar_system_id) do
    WandererApp.Api.MapSystem.read_by_map_and_solar_system!(%{
      map_id: map_id,
      solar_system_id: solar_system_id
    })
    |> WandererApp.Api.MapSystem.update_visible(%{visible: false})
  rescue
    error ->
      {:error, error}
  end

  def cleanup_labels!(%{labels: labels} = system, opts) do
    store_custom_labels? =
      Keyword.get(opts, :store_custom_labels)

    labels = get_filtered_labels(labels, store_custom_labels?)

    system
    |> update_labels!(%{
      labels: labels
    })
  end

  def cleanup_tags(system) do
    system
    |> WandererApp.Api.MapSystem.update_tag(%{
      tag: nil
    })
  end

  def cleanup_tags!(system) do
    system
    |> WandererApp.Api.MapSystem.update_tag!(%{
      tag: nil
    })
  end

  def cleanup_temporary_name(system) do
    system
    |> WandererApp.Api.MapSystem.update_temporary_name(%{
      temporary_name: nil
    })
  end

  def cleanup_temporary_name!(system) do
    system
    |> WandererApp.Api.MapSystem.update_temporary_name!(%{
      temporary_name: nil
    })
  end

  def cleanup_linked_sig_eve_id!(system) do
    system
    |> WandererApp.Api.MapSystem.update_linked_sig_eve_id!(%{
      linked_sig_eve_id: nil
    })
  end

  def get_filtered_labels(labels, store_custom_labels?) when is_binary(labels) do
    case Jason.decode(labels) do
      {:ok, %{} = decoded} ->
        filtered =
          %{"labels" => []}
          |> maybe_put_custom_label(decoded, store_custom_labels?)
          |> maybe_put_drifters(decoded)

        if Map.has_key?(filtered, "customLabel") or Map.has_key?(filtered, "drifters") do
          Jason.encode!(filtered)
        else
          nil
        end

      _ ->
        nil
    end
  end

  def get_filtered_labels(_, _store_custom_labels), do: nil

  defp maybe_put_custom_label(acc, %{"customLabel" => custom_label}, true)
       when is_binary(custom_label),
       do: Map.put(acc, "customLabel", custom_label)

  defp maybe_put_custom_label(acc, _decoded, _store_custom_labels), do: acc

  defp maybe_put_drifters(acc, %{"drifters" => drifters} = decoded)
       when drifters in ["single", "multiple"] do
    acc = Map.put(acc, "drifters", drifters)

    case Map.get(decoded, "driftersUpdatedAt") do
      updated_at when is_binary(updated_at) and updated_at != "" ->
        Map.put(acc, "driftersUpdatedAt", updated_at)

      _ ->
        acc
    end
  end

  defp maybe_put_drifters(acc, _decoded), do: acc

  def update_name(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_name(update)

  def update_description(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_description(update)

  def update_locked(system, update) do
    case WandererApp.Api.MapSystem.update_locked(system, update) do
      {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} ->
        WandererApp.Api.MapSystem.by_id!(system.id)
        |> WandererApp.Api.MapSystem.update_locked(update)

      {:ok, system} ->
        {:ok, system}
    end
  end

  def update_status(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_status(update)

  def update_tag(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_tag(update)

  def update_temporary_name(system, update) do
    system
    |> WandererApp.Api.MapSystem.update_temporary_name(update)
  end

  def update_custom_name(system, update) do
    system
    |> WandererApp.Api.MapSystem.update_custom_name(update)
  end

  def update_labels(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_labels(update)

  def update_labels!(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_labels!(update)

  def update_linked_sig_eve_id(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_linked_sig_eve_id(update)

  def update_linked_sig_eve_id!(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_linked_sig_eve_id!(update)

  def update_position(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_position(update)

  def update_position!(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_position!(update)

  def update_visible(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_visible(update)

  def update_visible!(system, update),
    do:
      system
      |> WandererApp.Api.MapSystem.update_visible!(update)
end

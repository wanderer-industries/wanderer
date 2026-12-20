defmodule WandererApp.Api.Changes.RequireMapAvailable do
  @moduledoc "Prevents map data writes during maintenance, including internal/background Ash actions."
  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, _context) do
    # Import intentionally nests these actions inside its single transaction.
    changeset =
      if WandererApp.Map.Maintenance.import_writer?(map_id(changeset, opts)),
        do: Ash.Changeset.set_context(changeset, %{warn_on_transaction_hooks?: false}),
        else: changeset

    Ash.Changeset.around_transaction(changeset, fn changeset, callback ->
      case map_id(changeset, opts) do
        nil ->
          callback.(changeset)

        map_id ->
          WandererApp.Map.Maintenance.database_write(map_id, fn -> callback.(changeset) end)
      end
    end)
  end

  defp map_id(changeset, opts) do
    case Keyword.get(opts, :via, :map_id) do
      :self ->
        Ash.Changeset.get_attribute(changeset, :id)

      :system ->
        case attribute(changeset, :system_id) do
          nil ->
            nil

          system_id ->
            case WandererApp.Repo.get(WandererApp.Api.MapSystem, system_id) do
              %{map_id: map_id} -> map_id
              _ -> nil
            end
        end

      :map_id ->
        attribute(changeset, :map_id)
    end
  end

  # Ash bulk streams can supply primary-key-only records. Never skip their guard.
  defp attribute(changeset, name) do
    case Ash.Changeset.get_attribute(changeset, name) do
      value when is_binary(value) ->
        value

      _ ->
        case Map.get(changeset.data, :id) do
          nil ->
            nil

          id ->
            case WandererApp.Repo.get(changeset.resource, id) do
              nil -> nil
              record -> Map.get(record, name)
            end
        end
    end
  end
end

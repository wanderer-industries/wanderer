defmodule WandererApp.Map.Operations.Transfer.Batch do
  @moduledoc """
  Typed batch writes used only inside the maintenance import transaction.

  Applies resource attribute types, constraints, required fields and defaults.
  Per-record Ash action hooks are intentionally not executed: Transfer holds the
  map's exclusive advisory lock and the runtime stays unloaded until resume.
  Import-specific behavior belongs in Transfer; ordinary CRUD remains unchanged.
  """

  alias WandererApp.{Map.Maintenance, Repo}

  @batch_size 500

  def new(resource) do
    attributes = Map.new(Ash.Resource.Info.attributes(resource), &{&1.name, &1})
    now = DateTime.utc_now()

    defaults =
      Map.new(attributes, fn {name, attribute} ->
        value =
          case name do
            :id -> nil
            name when name in [:inserted_at, :updated_at] -> now
            _ -> default(attribute.default)
          end

        {name, cast!(attribute, value)}
      end)

    %{resource: resource, attributes: attributes, defaults: defaults}
  end

  # Callers supply only their existing explicit import attribute allowlists.
  # Reuse resource types/constraints without invoking per-record CRUD actions.
  def cast_attribute(batch, key, value), do: cast!(Map.fetch!(batch.attributes, key), value)

  # Rows of one batch share a timestamp. Shift it per row where their order matters.
  def shift_timestamps(batch, offset_ms) do
    Map.update!(batch, :defaults, fn defaults ->
      Map.merge(defaults, %{
        inserted_at: DateTime.add(defaults.inserted_at, offset_ms, :millisecond),
        updated_at: DateTime.add(defaults.updated_at, offset_ms, :millisecond)
      })
    end)
  end

  def prepare(batch, attrs, existing \\ nil) do
    attrs =
      Map.new(attrs, fn {key, value} -> {key, cast_attribute(batch, key, value)} end)

    if existing && Enum.all?(attrs, fn {key, value} -> Map.get(existing, key) == value end) do
      nil
    else
      base =
        if existing,
          do: Map.take(existing, Map.keys(batch.attributes)),
          else: Map.put(batch.defaults, :id, Ecto.UUID.generate())

      row = base |> Map.merge(attrs) |> Map.put(:updated_at, batch.defaults.updated_at)

      Enum.each(batch.attributes, fn {name, attribute} ->
        if not attribute.allow_nil? and is_nil(row[name]),
          do: raise(ArgumentError, "Missing required import field #{name}")
      end)

      row
    end
  end

  def write(batch, rows, map_id) do
    unless Repo.in_transaction?() and Maintenance.enabled?(map_id) and
             Maintenance.import_writer?(map_id),
           do: raise(ArgumentError, "Batch writes require the maintenance import transaction")

    fields = Map.keys(batch.attributes) -- [:id]

    rows
    |> Enum.chunk_every(@batch_size)
    |> Enum.flat_map(fn chunk ->
      {_count, saved} =
        Repo.insert_all(batch.resource, chunk,
          conflict_target: [:id],
          on_conflict: {:replace, fields},
          returning: true
        )

      saved
    end)
  end

  defp cast!(attribute, value) do
    with {:ok, value} <- Ash.Type.cast_input(attribute.type, value, attribute.constraints),
         {:ok, value} <- Ash.Type.apply_constraints(attribute.type, value, attribute.constraints) do
      value
    else
      _ -> raise ArgumentError, "Invalid import field #{attribute.name}"
    end
  end

  defp default({module, function, args}), do: apply(module, function, args)
  defp default(function) when is_function(function, 0), do: function.()
  defp default(value), do: value
end

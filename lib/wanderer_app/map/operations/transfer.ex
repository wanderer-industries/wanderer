defmodule WandererApp.Map.Operations.Transfer do
  @moduledoc """
  Configurable, versioned map transfer. Imports commit database changes together,
  then refresh the runtime map. Target identity and account credentials stay local.
  """

  require Ash.Query
  require Logger

  alias WandererApp.Api
  alias WandererApp.Map.Operations.Transfer.{Document, Options}

  @ddrt Application.compile_env(:wanderer_app, :ddrt)
  @metadata ~w(custom_name description labels status tag temporary_name locked linked_sig_eve_id added_at)a
  @connection_fields ~w(type mass_status time_status ship_size_type wormhole_type locked count_of_passage custom_info)a
  @signature_fields ~w(eve_id name temporary_name description kind group type custom_info deleted linked_system_id)a
  @structure_fields ~w(solar_system_name solar_system_id structure_type_id structure_type name notes owner_name owner_ticker owner_id status end_time)a
  @map_fields ~w(description scope scopes only_tracked_characters)a
  @sections ~w(systems connections signatures comments structures hubs map_settings default_settings)a

  def export(map_id, opts \\ []) do
    options = Options.normalize(opts)

    safely(fn ->
      WandererApp.Repo.transaction(fn ->
        map = Api.Map.by_id!(map_id)

        systems =
          Api.MapSystem.read_all_by_map!(%{map_id: map_id})
          |> Enum.filter(&Options.matches_visibility?(&1, options.system_visibility))

        system_ids = Map.new(systems, &{&1.id, &1.solar_system_id})
        solar_ids = MapSet.new(Map.values(system_ids))

        connections =
          if options.include_connections do
            Api.MapConnection.read_by_map!(%{map_id: map_id})
            |> Enum.filter(
              &(MapSet.member?(solar_ids, &1.solar_system_source) and
                  MapSet.member?(solar_ids, &1.solar_system_target))
            )
            |> Enum.map(fn connection ->
              fields(connection, @connection_fields)
              |> Map.merge(%{
                "source" => connection.solar_system_source,
                "target" => connection.solar_system_target
              })
            end)
          else
            []
          end

        %{
          "version" => Document.version(),
          "exported_at" => DateTime.to_iso8601(DateTime.utc_now()),
          "map" => %{"name" => map.name, "slug" => map.slug},
          "options" => Map.new(options, fn {key, value} -> {Atom.to_string(key), value} end),
          "systems" => Enum.map(systems, &export_system(&1, options)),
          "connections" => connections,
          "signatures" =>
            export_children(
              Api.MapSystemSignature,
              system_ids,
              options.include_signatures,
              @signature_fields
            ),
          "comments" =>
            export_children(Api.MapSystemComment, system_ids, options.include_comments, [:text]),
          "structures" =>
            export_children(
              Api.MapSystemStructure,
              system_ids,
              options.include_structures,
              @structure_fields
            ),
          "hubs" =>
            if(options.include_hubs,
              do:
                Enum.filter(map.hubs || [], fn hub ->
                  options.system_visibility == "all" or
                    MapSet.member?(solar_ids, Document.id(hub))
                end),
              else: []
            ),
          "map_settings" =>
            if(options.include_map_settings,
              do: fields(map, @map_fields ++ [:options]),
              else: %{}
            ),
          "default_settings" => export_defaults(map_id, options.include_default_settings)
        }
      end)
    end)
  end

  def normalize_document(data), do: Document.normalize(data)

  def preview(data, opts \\ []) do
    with {:ok, document} <- Document.normalize(data) do
      selected = select_document(document, Options.normalize(opts))

      counts =
        Map.new(@sections, fn section ->
          value = Map.get(selected, Atom.to_string(section))

          count =
            cond do
              is_list(value) -> length(value)
              is_map(value) -> if(map_size(value) > 0, do: 1, else: 0)
              is_binary(value) -> 1
              true -> 0
            end

          {section, count}
        end)

      {:ok, counts}
    end
  end

  def import(map_id, data, _user_id, character_id, opts \\ []) do
    with {:ok, document} <- Document.normalize(data) do
      options = Options.normalize(opts)
      selected = select_document(document, options)

      result =
        safely(fn ->
          Ash.transact(Api.Map, fn ->
            # Serialize imports into the same map, including retries from multiple clients.
            WandererApp.Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [map_id])
            map = Api.Map.by_id!(map_id)

            initial =
              Api.MapSystem.read_all_by_map!(%{map_id: map_id})
              |> Map.new(&{&1.solar_system_id, &1})

            {systems, count} = import_systems(map_id, selected["systems"], initial, options)
            character = Api.Character.by_id!(character_id)

            %{
              systems: count,
              connections: import_connections(map_id, selected["connections"], systems, options),
              signatures: import_signatures(selected["signatures"], systems, character, options),
              comments:
                import_children(
                  Api.MapSystemComment,
                  selected["comments"],
                  systems,
                  map_id,
                  character,
                  [:text],
                  options
                ),
              structures:
                import_children(
                  Api.MapSystemStructure,
                  selected["structures"],
                  systems,
                  map_id,
                  character,
                  @structure_fields,
                  options
                ),
              hubs: import_hubs(map, selected, options),
              map_settings: import_settings(map, selected["map_settings"]),
              default_settings: import_defaults(map_id, selected["default_settings"], character)
            }
          end)
        end)

      case result do
        {:ok, stats} ->
          case safely(fn -> refresh_runtime(map_id) end) do
            {:error, _} -> {:error, :runtime_refresh_failed}
            _ -> {:ok, stats}
          end

        error ->
          error
      end
    end
  end

  defp export_system(system, options) do
    base = %{
      "solar_system_id" => system.solar_system_id,
      "name" =>
        if(options.include_system_metadata,
          do: system.name,
          else: system_name(system.solar_system_id)
        ),
      "position" => %{"x" => system.position_x, "y" => system.position_y},
      "visible" => system.visible != false
    }

    if options.include_system_metadata, do: Map.merge(base, fields(system, @metadata)), else: base
  end

  defp export_children(_resource, _systems, false, _fields), do: []

  defp export_children(resource, systems, true, attributes) do
    ids = Map.keys(systems)

    resource
    |> Ash.Query.filter(system_id in ^ids)
    |> Ash.read!(page: false)
    |> Enum.map(fn record ->
      fields(record, attributes)
      |> Map.merge(%{
        "source_id" => record.id,
        "solar_system_id" => Map.fetch!(systems, record.system_id)
      })
    end)
  end

  defp export_defaults(_map_id, false), do: nil

  defp export_defaults(map_id, true) do
    case Api.MapDefaultSettings.get_by_map_id!(%{map_id: map_id}) do
      [settings | _] -> settings.settings
      [] -> nil
    end
  end

  defp select_document(document, options) do
    systems =
      document["systems"]
      |> Enum.filter(&Options.matches_visibility?(&1, options.system_visibility))
      |> Enum.uniq_by(& &1["solar_system_id"])
      |> Enum.map(fn system ->
        if options.include_system_metadata,
          do: system,
          else: Map.drop(system, ["name" | Enum.map(@metadata, &Atom.to_string/1)])
      end)

    ids = MapSet.new(systems, & &1["solar_system_id"])

    document
    |> Map.put("systems", systems)
    |> Map.put(
      "connections",
      if(options.include_connections,
        do:
          Enum.filter(
            document["connections"],
            &(MapSet.member?(ids, &1["source"]) and MapSet.member?(ids, &1["target"]))
          ),
        else: []
      )
    )
    |> select_children("signatures", options.include_signatures, ids)
    |> select_children("comments", options.include_comments, ids)
    |> select_children("structures", options.include_structures, ids)
    |> Map.put(
      "hubs",
      if(options.include_hubs,
        do:
          Enum.filter(
            document["hubs"],
            &(options.system_visibility == "all" or MapSet.member?(ids, Document.id(&1)))
          ),
        else: []
      )
    )
    |> Map.put(
      "map_settings",
      if(options.include_map_settings, do: Map.get(document, "map_settings", %{}), else: %{})
    )
    |> Map.put(
      "default_settings",
      if(options.include_default_settings, do: document["default_settings"], else: nil)
    )
  end

  defp select_children(document, section, enabled, ids) do
    values =
      if enabled,
        do:
          Enum.filter(document[section], &MapSet.member?(ids, Document.id(&1["solar_system_id"]))),
        else: []

    Map.put(document, section, values)
  end

  defp import_systems(map_id, records, initial, options) do
    Enum.reduce(records, {initial, 0}, fn record, {systems, count} ->
      id = record["solar_system_id"]
      existing = systems[id]
      restore = existing && existing.visible == false && record["visible"]

      if existing && not options.overwrite_existing && not restore do
        {systems, count}
      else
        attrs =
          attributes(record, @metadata)
          |> Map.merge(%{visible: record["visible"]})
          |> Map.merge(position_attributes(record["position"]))

        attrs =
          if is_binary(record["name"]), do: Map.put(attrs, :name, record["name"]), else: attrs

        saved =
          if existing do
            save_changed(existing, attrs, :import)
          else
            canonical_name = system_name(id)
            name = record["name"] || canonical_name

            Api.MapSystem.create!(
              Map.merge(%{map_id: map_id, solar_system_id: id, name: name}, attrs)
            )
          end

        {Map.put(systems, id, saved), count + if(saved == existing, do: 0, else: 1)}
      end
    end)
  end

  defp position_attributes(%{"x" => x, "y" => y}),
    do: %{position_x: round(x), position_y: round(y)}

  defp position_attributes(_), do: %{}

  defp system_name(id) do
    case WandererApp.CachedInfo.get_system_static_info(id) do
      {:ok, info} -> info.solar_system_name
      _ -> WandererApp.Repo.rollback({:unknown_system, id})
    end
  end

  defp import_connections(_map_id, [], _systems, _options), do: 0

  defp import_connections(map_id, records, systems, options) do
    initial =
      Api.MapConnection.read_by_map!(%{map_id: map_id})
      |> Map.new(&{pair(&1.solar_system_source, &1.solar_system_target), &1})

    {_connections, count} =
      Enum.reduce(records, {initial, 0}, fn record, {connections, count} ->
        source = record["source"]
        target = record["target"]
        require_system!(systems, source)
        require_system!(systems, target)
        key = pair(source, target)
        existing = connections[key]
        attrs = attributes(record, @connection_fields)

        saved =
          cond do
            existing && not options.overwrite_existing ->
              existing

            existing ->
              save_changed(existing, attrs)

            true ->
              Api.MapConnection.create!(
                Map.merge(attrs, %{
                  map_id: map_id,
                  solar_system_source: source,
                  solar_system_target: target
                })
              )
          end

        {Map.put(connections, key, saved), count + if(saved != existing, do: 1, else: 0)}
      end)

    count
  end

  defp import_signatures(records, systems, character, options) do
    ids = Enum.map(systems, fn {_id, system} -> system.id end)

    initial =
      Api.MapSystemSignature.by_system_ids!(ids) |> Map.new(&{{&1.system_id, &1.eve_id}, &1})

    {_signatures, count} =
      Enum.reduce(records, {initial, 0}, fn record, {signatures, count} ->
        system = require_system!(systems, Document.id(record["solar_system_id"]))
        key = {system.id, record["eve_id"]}
        existing = signatures[key]
        attrs = attributes(record, @signature_fields)

        saved =
          cond do
            existing && not options.overwrite_existing ->
              existing

            existing ->
              save_changed(existing, attrs)

            true ->
              Api.MapSystemSignature.create!(
                Map.merge(attrs, %{system_id: system.id, character_eve_id: character.eve_id})
              )
          end

        {Map.put(signatures, key, saved), count + if(saved == existing, do: 0, else: 1)}
      end)

    count
  end

  defp import_children(resource, records, systems, map_id, character, accepted, options) do
    ids = Enum.map(systems, fn {_id, system} -> system.id end)

    initial =
      resource
      |> Ash.Query.filter(system_id in ^ids)
      |> Ash.read!(page: false)
      |> Map.new(&{&1.id, &1})

    {_children, count} =
      Enum.reduce(records, {initial, 0}, fn record, {children, count} ->
        system = require_system!(systems, Document.id(record["solar_system_id"]))
        source_id = record["source_id"] || Jason.encode!(record)

        id =
          if Map.has_key?(children, source_id),
            do: source_id,
            else: UUID.uuid5(map_id, "#{resource}:#{source_id}")

        existing = children[id]
        attrs = attributes(record, accepted) |> Map.put(:system_id, system.id)

        actor_attrs =
          if resource == Api.MapSystemComment,
            do: %{character_id: character.id},
            else: %{character_eve_id: character.eve_id}

        saved =
          cond do
            existing && not options.overwrite_existing ->
              existing

            existing ->
              save_changed(existing, Map.drop(attrs, [:system_id]))

            true ->
              resource
              |> Ash.Changeset.for_create(:create, Map.merge(attrs, actor_attrs))
              |> Ash.Changeset.force_change_attribute(:id, id)
              |> Ash.create!()
          end

        {Map.put(children, id, saved), count + if(saved == existing, do: 0, else: 1)}
      end)

    count
  end

  defp import_hubs(_map, _document, %{include_hubs: false}), do: 0
  defp import_hubs(_map, %{"options" => %{"include_hubs" => false}}, _options), do: 0

  defp import_hubs(map, document, options) do
    hubs = document["hubs"]
    current = map.hubs || []
    ids = MapSet.new(document["systems"], & &1["solar_system_id"])

    preserved =
      if options.overwrite_existing do
        Enum.reject(
          current,
          &(options.system_visibility == "all" or MapSet.member?(ids, Document.id(&1)))
        )
      else
        current
      end

    selected = Enum.uniq(preserved ++ hubs)

    if current == selected do
      0
    else
      Api.Map.update_hubs!(map, %{hubs: selected})
      length(current -- selected) + length(selected -- current)
    end
  end

  defp import_settings(_map, settings) when map_size(settings) == 0, do: 0

  defp import_settings(map, settings) do
    attrs = attributes(settings, @map_fields)
    updated = if map_size(attrs) > 0, do: save_changed(map, attrs), else: map

    updated =
      if Map.has_key?(settings, "options") && updated.options != settings["options"],
        do: Api.Map.update_options!(updated, %{options: settings["options"]}),
        else: updated

    if updated == map, do: 0, else: 1
  end

  defp import_defaults(_map_id, nil, _character), do: 0

  defp import_defaults(map_id, settings, character) do
    case Api.MapDefaultSettings.get_by_map_id!(%{map_id: map_id}) do
      [existing | _] ->
        if existing.settings == settings do
          0
        else
          Api.MapDefaultSettings.update!(existing, %{settings: settings}, actor: character)
          1
        end

      [] ->
        Api.MapDefaultSettings.create!(%{map_id: map_id, settings: settings}, actor: character)
        1
    end
  end

  defp require_system!(systems, id),
    do: systems[id] || WandererApp.Repo.rollback({:missing_system, id})

  defp save_changed(record, attrs, action \\ :update) do
    changeset = Ash.Changeset.for_update(record, action, attrs)

    if changeset.valid? and map_size(changeset.attributes) == 0,
      do: record,
      else: Ash.update!(changeset, atomic_upgrade?: false)
  end

  defp pair(source, target), do: Enum.sort([source, target]) |> List.to_tuple()
  defp fields(record, keys), do: Map.new(keys, &{Atom.to_string(&1), Map.get(record, &1)})

  defp attributes(record, keys),
    do:
      Map.new(
        Enum.filter(keys, &Map.has_key?(record, Atom.to_string(&1))),
        &{&1, record[Atom.to_string(&1)]}
      )

  defp safely(operation) do
    operation.()
  rescue
    error ->
      Logger.error("Map transfer failed: #{Exception.message(error)}")
      {:error, :transfer_failed}
  end

  defp refresh_runtime(map_id) do
    case WandererApp.Map.get_map(map_id) do
      {:ok, cached} ->
        map = Api.Map.by_id!(map_id)
        systems = Api.MapSystem.read_visible_by_map!(%{map_id: map_id})
        system_map = Map.new(systems, &{&1.solar_system_id, &1})

        connections =
          Api.MapConnection.read_by_map!(%{map_id: map_id})
          |> Enum.filter(
            &(Map.has_key?(system_map, &1.solar_system_source) and
                Map.has_key?(system_map, &1.solar_system_target))
          )
          |> Map.new(&{"#{&1.solar_system_source}_#{&1.solar_system_target}", &1})

        {:ok, options} = WandererApp.MapRepo.options_to_form_data(map)

        update = %{
          systems: system_map,
          connections: connections,
          hubs: map.hubs || [],
          scope: map.scope,
          scopes: map.scopes,
          options: options
        }

        WandererApp.Map.update_map(map_id, update)
        WandererApp.Map.Server.Impl.update_options(map_id, options)
        @ddrt.delete(Map.keys(cached.systems), "rtree_#{map_id}")
        WandererApp.Map.Server.SystemsImpl.init_map_systems(map_id, systems)
        WandererApp.Map.Server.Impl.broadcast!(map_id, :load_map)

      _ ->
        :ok
    end
  end
end

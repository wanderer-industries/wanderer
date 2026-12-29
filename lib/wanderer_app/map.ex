defmodule WandererApp.Map do
  @moduledoc """
  Represents the map structure and exposes actions that can be taken to update
  it
  """
  import Ecto.Query

  require Logger

  @map_state_cache :map_state_cache
  alias WandererApp.Map.Maintenance
  # Default plan indicates no active subscription (free tier)
  @default_subscription_plan :alpha

  defstruct map_id: nil,
            name: nil,
            scope: :none,
            scopes: nil,
            owner_id: nil,
            characters: [],
            systems: Map.new(),
            hubs: [],
            connections: Map.new(),
            acls: [],
            options: Map.new(),
            characters_limit: nil,
            hubs_limit: nil,
            sse_enabled: false,
            webhooks_enabled: false,
            subscription_plan: @default_subscription_plan,
            intel_source_map_id: nil

  def new(
        %{id: map_id, name: name, scope: scope, owner_id: owner_id, acls: acls, hubs: hubs} =
          input
      ) do
    # Extract the new scopes array field if present (nil if not set)
    scopes = Map.get(input, :scopes)
    # Extract SSE/webhooks settings (default to false if not present)
    sse_enabled = Map.get(input, :sse_enabled, false)
    webhooks_enabled = Map.get(input, :webhooks_enabled, false)
    # Intel sharing source. Must live on this struct rather than being read from
    # the Ash resource on demand: the map-state cache holds a %WandererApp.Map{}
    # under :map, and every consumer pattern-matches it. Reading it from the Ash
    # struct instead would mean caching the Ash resource here, which breaks the
    # update_*!/2 callers in Map.Server.Impl and AclsImpl.
    intel_source_map_id = Map.get(input, :intel_source_map_id)

    map =
      struct!(__MODULE__,
        map_id: map_id,
        scope: scope,
        scopes: scopes,
        owner_id: owner_id,
        name: name,
        acls: acls,
        hubs: hubs,
        sse_enabled: sse_enabled,
        webhooks_enabled: webhooks_enabled,
        intel_source_map_id: intel_source_map_id
      )

    update_map(map_id, map)

    map
  end

  def get_map(map_id) do
    case Cachex.get(:map_cache, map_id) do
      {:ok, nil} ->
        {:error, :not_found}

      {:ok, map} ->
        {:ok, map}
    end
  end

  def get_map!(map_id) do
    case get_map(map_id) do
      {:ok, map} ->
        map

      error ->
        Logger.error("Failed to get map #{map_id}: #{inspect(error)}")
        %{}
    end
  end

  def update_map(map_id, map_update) do
    Maintenance.runtime_write(map_id, fn ->
      Cachex.get_and_update(:map_cache, map_id, fn map ->
        case map do
          nil ->
            {:commit, map_update}

          _ ->
            {:commit, Map.merge(map, map_update)}
        end
      end)
    end)
  end

  def get_map_state(map_id, init_if_empty? \\ true) do
    if Maintenance.runtime_allowed?(map_id) do
      do_get_map_state(map_id, init_if_empty?)
    else
      {:error, :maintenance}
    end
  end

  defp do_get_map_state(map_id, init_if_empty?) do
    case Cachex.get(@map_state_cache, map_id) do
      {:ok, nil} ->
        case init_if_empty? do
          true ->
            map_state = WandererApp.Map.Server.Impl.do_init_state(map_id: map_id)

            Maintenance.runtime_write(map_id, fn ->
              Cachex.put(@map_state_cache, map_id, map_state)
              {:ok, map_state}
            end)

          _ ->
            {:ok, nil}
        end

      {:ok, map_state} ->
        {:ok, map_state}
    end
  end

  def get_map_state!(map_id) do
    case get_map_state(map_id) do
      {:ok, map_state} ->
        map_state

      {:error, :maintenance} ->
        raise "Map is in maintenance mode"

      _ ->
        Logger.error("Failed to get map_state #{map_id}")
        throw("Failed to get map_state #{map_id}")
    end
  end

  def update_map_state(map_id, state_update),
    do:
      Maintenance.runtime_write(map_id, fn ->
        Cachex.get_and_update(@map_state_cache, map_id, fn map_state ->
          case map_state do
            nil ->
              new_state = WandererApp.Map.Server.Impl.do_init_state(map_id: map_id)
              {:commit, Map.merge(new_state, state_update)}

            _ ->
              {:commit, Map.merge(map_state, state_update)}
          end
        end)
      end)

  def delete_map_state(map_id), do: Cachex.del(@map_state_cache, map_id)

  def delete_map(map_id), do: Cachex.del(:map_cache, map_id)

  def get_characters_limit(map_id),
    do: {:ok, map_id |> get_map!() |> Map.get(:characters_limit, 50)}

  def get_hubs_limit(map_id),
    do: {:ok, map_id |> get_map!() |> Map.get(:hubs_limit, 20)}

  def is_subscription_active?(map_id),
    do: is_subscription_active?(map_id, WandererApp.Env.map_subscriptions_enabled?())

  def is_subscription_active?(_map_id, false), do: {:ok, true}

  def is_subscription_active?(map_id, _map_subscriptions_enabled) do
    {:ok, %{plan: plan}} = WandererApp.Map.SubscriptionManager.get_active_map_subscription(map_id)
    {:ok, plan != @default_subscription_plan}
  end

  def get_options(map_id),
    do: {:ok, map_id |> get_map!() |> Map.get(:options, Map.new())}

  def get_tracked_character_ids(map_id) do
    all_characters =
      map_id
      |> get_map!()
      |> Map.get(:characters, [])

    tracked =
      all_characters
      |> Enum.filter(fn character_id ->
        {:ok, tracking_start_time} =
          WandererApp.Cache.lookup(
            "character:#{character_id}:map:#{map_id}:tracking_start_time",
            nil
          )

        not is_nil(tracking_start_time)
      end)

    :telemetry.execute(
      [:wanderer_app, :map, :tracked_characters, :count],
      %{
        tracked_count: length(tracked),
        total_count: length(all_characters),
        system_time: System.system_time()
      },
      %{map_id: map_id}
    )

    {:ok, tracked}
  end

  @doc """
  Returns a full list of characters in the map
  """
  def list_characters(map_id),
    do:
      map_id
      |> get_map!()
      |> Map.get(:characters, [])
      |> Enum.map(fn character_id ->
        WandererApp.Character.get_map_character!(map_id, character_id)
      end)

  def list_systems(map_id),
    do: {:ok, map_id |> get_map!() |> Map.get(:systems, Map.new()) |> Map.values()}

  def list_systems!(map_id) do
    {:ok, systems} = list_systems(map_id)
    systems
  end

  def list_hubs(map_id) do
    {:ok, map} = map_id |> get_map()

    {:ok, map |> Map.get(:hubs, [])}
  end

  def list_hubs(map_id, hubs) do
    {:ok, _map} = map_id |> get_map()

    {:ok, hubs}
  end

  def list_connections(map_id),
    do: {:ok, map_id |> get_map!() |> Map.get(:connections, Map.new()) |> Map.values()}

  def list_connections!(map_id) do
    {:ok, connections} = list_connections(map_id)
    connections
  end

  def get_connection(map_id, solar_system_source, solar_system_target),
    do:
      map_id
      |> get_map!()
      |> Map.get(:connections, Map.new())
      |> Map.get("#{solar_system_source}_#{solar_system_target}")

  def add_characters!(map, []), do: map

  def add_characters!(%{map_id: map_id} = map, characters) when is_list(characters) do
    # Get current characters list once
    current_characters = Map.get(map, :characters, [])

    characters_ids =
      characters
      |> Enum.map(fn %{character_id: char_id} -> char_id end)

    # Filter out characters that already exist
    new_character_ids =
      characters_ids
      |> Enum.reject(fn char_id -> char_id in current_characters end)

    # If all characters already exist, return early
    if new_character_ids == [] do
      map
    else
      case update_map(map_id, %{characters: new_character_ids ++ current_characters}) do
        {:commit, map} ->
          map

        _ ->
          map
      end
    end
  end

  def add_character(
        map_id,
        %{
          id: character_id
        } = _character
      ) do
    characters = map_id |> get_map!() |> Map.get(:characters, [])

    case not (characters |> Enum.member?(character_id)) do
      true ->
        map_id
        |> update_map(%{characters: [character_id | characters]})

        :ok

      _ ->
        :ok
    end
  end

  def get_system_characters(map_id, solar_system_id),
    do:
      map_id
      |> list_characters()
      |> filter(%{solar_system_id: solar_system_id}, match: :any)

  @doc """
  Removes a character with a given id
  """
  def remove_character(map_id, character_id) do
    characters = map_id |> get_map!() |> Map.get(:characters, [])

    case characters |> Enum.member?(character_id) do
      true ->
        map_id
        |> update_map(%{characters: characters |> Enum.reject(fn id -> id == character_id end)})

        :ok

      _ ->
        :ok
    end
  end

  def check_location(map_id, location) do
    case find_system_by_location(map_id, location) do
      nil ->
        {:ok, location}

      %{} ->
        {:error, :already_exists}
    end
  end

  def find_system_by_location(_map_id, nil), do: nil

  def find_system_by_location(map_id, %{solar_system_id: solar_system_id} = _location) do
    case map_id |> get_map!() |> Map.get(:systems, Map.new()) |> Map.get(solar_system_id) do
      nil ->
        nil

      %{visible: true} = system ->
        system

      _system ->
        nil
    end
  end

  def check_connection(
        map_id,
        %{solar_system_id: solar_system_id} = _location,
        %{solar_system_id: old_solar_system_id} = _old_location
      ) do
    case map_id
         |> get_map!()
         |> Map.get(:connections, Map.new())
         |> is_connection_exist?(%{
           solar_system_source: solar_system_id,
           solar_system_target: old_solar_system_id
         }) do
      true ->
        {:error, :already_exists}

      _ ->
        :ok
    end
  end

  def update_subscription_settings!(%{map_id: map_id} = _map, subscription_settings) do
    characters_limit = Map.get(subscription_settings, :characters_limit)
    hubs_limit = Map.get(subscription_settings, :hubs_limit)
    plan = Map.get(subscription_settings, :plan, @default_subscription_plan)

    map_id
    |> update_map(%{
      characters_limit: characters_limit,
      hubs_limit: hubs_limit,
      subscription_plan: plan
    })

    map_id
    |> get_map!()
  end

  def update_options!(%{map_id: map_id} = _map, options) do
    map_id
    |> update_map(%{options: options})

    map_id
    |> get_map!()
  end

  @doc """
  Updates the intel sharing source in the map cache.

  Mirrors `update_options!/2`. The value belongs on the `%WandererApp.Map{}`
  struct rather than being copied from the Ash resource, so that the map-state
  cache's `:map` key keeps holding the struct every other consumer expects.
  """
  def update_intel_source_map_id!(%{map_id: map_id} = _map, intel_source_map_id) do
    map_id
    |> update_map(%{intel_source_map_id: intel_source_map_id})

    map_id
    |> get_map!()
  end

  @doc """
  Updates SSE enabled setting in the map cache.
  Called when the map's sse_enabled setting changes.
  """
  def update_sse_enabled(map_id, sse_enabled)
      when is_binary(map_id) and is_boolean(sse_enabled) do
    update_map(map_id, %{sse_enabled: sse_enabled})
    :ok
  end

  @doc """
  Updates webhooks enabled setting in the map cache.
  Called when the map's webhooks_enabled setting changes.
  """
  def update_webhooks_enabled(map_id, webhooks_enabled)
      when is_binary(map_id) and is_boolean(webhooks_enabled) do
    update_map(map_id, %{webhooks_enabled: webhooks_enabled})
    :ok
  end

  @doc """
  Checks if SSE is enabled for a map using the cache.
  Falls back to DB query if map is not in cache.
  Returns a boolean (defaults to false if map not found).
  """
  def sse_enabled?(map_id) do
    case get_map(map_id) do
      {:ok, map} ->
        Map.get(map, :sse_enabled, false)

      {:error, :not_found} ->
        # Cache miss - fall back to DB
        case WandererApp.Api.Map.by_id(map_id) do
          {:ok, db_map} -> db_map.sse_enabled
          _ -> false
        end
    end
  end

  @doc """
  Checks if SSE is enabled for a map with explicit not_found handling.
  Returns {:ok, boolean} or {:error, :not_found}.
  """
  def sse_enabled_with_status(map_id) do
    case get_map(map_id) do
      {:ok, map} ->
        {:ok, Map.get(map, :sse_enabled, false)}

      {:error, :not_found} ->
        # Cache miss - fall back to DB
        case WandererApp.Api.Map.by_id(map_id) do
          {:ok, db_map} -> {:ok, db_map.sse_enabled}
          _ -> {:error, :not_found}
        end
    end
  end

  @doc """
  Checks if webhooks are enabled for a map using the cache.
  Falls back to DB query if map is not in cache.
  """
  def webhooks_enabled?(map_id) do
    case get_map(map_id) do
      {:ok, map} ->
        Map.get(map, :webhooks_enabled, false)

      {:error, :not_found} ->
        # Cache miss - fall back to DB
        case WandererApp.Api.Map.by_id(map_id) do
          {:ok, db_map} -> db_map.webhooks_enabled
          _ -> false
        end
    end
  end

  @doc """
  Checks if subscription is active for a map using the cache.
  Returns {:ok, true} if active, {:ok, false} if not, or {:error, :not_cached} if not in cache.

  Note: In CE mode (subscriptions disabled), use is_subscription_active?/1 which
  handles this case without cache lookup.
  """
  def subscription_active_cached?(map_id) do
    case get_map(map_id) do
      {:ok, map} ->
        plan = Map.get(map, :subscription_plan, @default_subscription_plan)
        {:ok, plan != @default_subscription_plan}

      _ ->
        {:error, :not_cached}
    end
  end

  def add_systems!(map, []), do: map

  # Writes the cache once: every cache read and write copies the whole map
  def add_systems!(%{map_id: map_id} = map, new_systems) do
    systems = map_id |> get_map!() |> Map.get(:systems, Map.new())

    systems =
      Enum.reduce(new_systems, systems, fn %{solar_system_id: solar_system_id} = system, acc ->
        Map.put_new(acc, solar_system_id, system)
      end)

    update_map(map_id, %{systems: systems})

    map
  end

  def add_system(map_id, %{solar_system_id: solar_system_id} = system) do
    systems = map_id |> get_map!() |> Map.get(:systems, Map.new())

    case not Map.has_key?(systems, solar_system_id) do
      true ->
        map_id
        |> update_map(%{systems: Map.put(systems, solar_system_id, system)})

        :ok

      _ ->
        :ok
    end
  end

  def update_system_by_solar_system_id(
        map_id,
        update
      ) do
    updated_systems =
      map_id |> get_map!() |> Map.get(:systems, Map.new()) |> update_by_solar_system_id(update)

    map_id
    |> update_map(%{systems: updated_systems})

    :ok
  end

  def remove_system(map_id, solar_system_id) do
    systems = map_id |> get_map!() |> Map.get(:systems, Map.new())

    case systems |> Map.get(solar_system_id) do
      nil ->
        :ok

      _system ->
        map_id
        |> update_map(%{systems: Map.drop(systems, [solar_system_id])})

        :ok
    end
  end

  def remove_systems(_map_id, []), do: :ok

  def remove_systems(map_id, [solar_system_id | rest]) do
    :ok = remove_system(map_id, solar_system_id)
    remove_systems(map_id, rest)
  end

  def add_hub(map_id, %{solar_system_id: solar_system_id} = _hub_info) do
    hubs = map_id |> get_map!() |> Map.get(:hubs, [])

    case hubs |> Enum.member?("#{solar_system_id}") do
      false ->
        map_id
        |> update_map(%{hubs: ["#{solar_system_id}" | hubs]})

        :ok

      _ ->
        :ok
    end
  end

  def remove_hub(map_id, %{solar_system_id: solar_system_id} = _hub_info) do
    hubs = map_id |> get_map!() |> Map.get(:hubs, [])

    case hubs |> Enum.member?("#{solar_system_id}") do
      true ->
        map_id
        |> update_map(%{hubs: Enum.reject(hubs, fn hub -> hub == "#{solar_system_id}" end)})

        :ok

      _ ->
        :ok
    end
  end

  def add_connections!(map, []), do: map

  def add_connections!(%{map_id: map_id} = map, new_connections) do
    connections = map_id |> get_map!() |> Map.get(:connections, Map.new())

    connections =
      Enum.reduce(new_connections, connections, fn connection, acc ->
        if is_connection_exist?(acc, connection) do
          acc
        else
          %{solar_system_source: source, solar_system_target: target} = connection
          Map.put(acc, "#{source}_#{target}", connection)
        end
      end)

    update_map(map_id, %{connections: connections})

    map
  end

  def add_connection(
        map_id,
        %{solar_system_source: solar_system_source, solar_system_target: solar_system_target} =
          connection
      ) do
    connections = map_id |> get_map!() |> Map.get(:connections, Map.new())

    case not (connections |> is_connection_exist?(connection)) do
      true ->
        map_id
        |> update_map(%{
          connections:
            Map.put_new(connections, "#{solar_system_source}_#{solar_system_target}", connection)
        })

        :ok

      _ ->
        :ok
    end
  end

  def is_connection_exist?(
        connections,
        %{solar_system_source: solar_system_source, solar_system_target: solar_system_target} =
          _connection
      ) do
    connections |> Map.has_key?("#{solar_system_source}_#{solar_system_target}") or
      connections |> Map.has_key?("#{solar_system_target}_#{solar_system_source}")
  end

  def update_connection(
        map_id,
        %{solar_system_source: solar_system_source, solar_system_target: solar_system_target} =
          connection
      ) do
    connections = map_id |> get_map!() |> Map.get(:connections, Map.new())

    map_id
    |> update_map(%{
      connections:
        Map.put(connections, "#{solar_system_source}_#{solar_system_target}", connection)
    })

    :ok
  end

  def remove_connection(
        map_id,
        %{solar_system_source: solar_system_source, solar_system_target: solar_system_target} =
          _connection
      ) do
    connections = map_id |> get_map!() |> Map.get(:connections, Map.new())

    map_id
    |> update_map(%{
      connections: Map.drop(connections, ["#{solar_system_source}_#{solar_system_target}"])
    })

    :ok
  end

  def remove_connections(_map_id, []), do: :ok

  def remove_connections(map_id, [connection | rest]) do
    :ok = remove_connection(map_id, connection)
    remove_connections(map_id, rest)
  end

  def find_connections(map_id, solar_system_id),
    do:
      map_id
      |> list_connections!()
      |> filter(
        %{solar_system_source: solar_system_id, solar_system_target: solar_system_id},
        match: :any
      )

  def find_connection(
        map_id,
        solar_system_source,
        solar_system_target
      ) do
    connections =
      map_id
      |> get_map!()
      |> Map.get(:connections, Map.new())

    case connections
         |> Map.get("#{solar_system_source}_#{solar_system_target}") do
      nil ->
        {:ok,
         connections
         |> Map.get("#{solar_system_target}_#{solar_system_source}")}

      connection ->
        {:ok, connection}
    end
  end

  def get_by_id(list, id) do
    case find(list, %{id: id}, match: :any) do
      %{} = item -> {:ok, item}
      nil -> {:error, :item_not_found}
    end
  end

  def find(list, %{} = attrs, match: :any) do
    list
    |> Enum.find(fn item ->
      Enum.any?(attrs, &has_equal_attribute?(item, &1))
    end)
  end

  def find(list, %{} = attrs, match: :all) do
    list
    |> Enum.find(fn item ->
      Enum.all?(attrs, &has_equal_attribute?(item, &1))
    end)
  end

  def filter(list, %{} = attrs, match: :any) do
    list
    |> Enum.filter(fn item ->
      Enum.any?(attrs, &has_equal_attribute?(item, &1))
    end)
  end

  defp has_equal_attribute?(%{} = map, {key, {:case_insensitive, value}}) when is_binary(value) do
    String.downcase(Map.get(map, key, "")) == String.downcase(value)
  end

  defp has_equal_attribute?(%{} = map, {key, value}) do
    Map.get(map, key) == value
  end

  defp update_by_solar_system_id(systems, %{solar_system_id: solar_system_id} = item) do
    case systems |> Map.get(solar_system_id) do
      nil ->
        systems

      system ->
        systems |> Map.put(solar_system_id, system |> Map.merge(item))
    end
  end

  @doc """
  Returns the raw activity data that can be processed by WandererApp.Character.Activity.
  Includes every character with any recorded activity on the map (passages,
  connections, or signatures), not only those who have passages.
  If days parameter is provided, filters activity to that time period.
  """
  def get_character_activity(map_id, days \\ nil) do
    with {:ok, _map} <- WandererApp.Api.Map.by_id(map_id) do
      # Calculate cutoff date if days is provided
      cutoff_date =
        if days, do: DateTime.utc_now() |> DateTime.add(-days * 24 * 3600, :second), else: nil

      # Each helper returns a list of {character, count} tuples.
      passages = get_passages_activity(map_id, cutoff_date)
      connections = get_connections_activity(map_id, cutoff_date)
      signatures = get_signatures_activity(map_id, cutoff_date)

      passages_counts = counts_by_character(passages)
      connections_counts = counts_by_character(connections)
      signatures_counts = counts_by_character(signatures)

      # Build the result from the UNION of all characters with any activity, so a
      # contributor is never dropped just because they have no passages.
      result =
        (passages ++ connections ++ signatures)
        |> Enum.map(fn {character, _count} -> {character.id, character} end)
        |> Map.new()
        |> Enum.map(fn {character_id, character} ->
          %{
            character: character,
            passages: Map.get(passages_counts, character_id, 0),
            connections: Map.get(connections_counts, character_id, 0),
            signatures: Map.get(signatures_counts, character_id, 0),
            timestamp: DateTime.utc_now(),
            character_id: character_id,
            user_id: character.user_id
          }
        end)

      {:ok, result}
    end
  end

  defp counts_by_character(entries) do
    Map.new(entries, fn {character, count} -> {character.id, count} end)
  end

  defp get_passages_activity(map_id, nil) do
    # Query all map chain passages without time filter
    from(p in WandererApp.Api.MapChainPassages,
      join: c in assoc(p, :character),
      where: p.map_id == ^map_id,
      group_by: [c.id],
      select: {c, count(p.id)}
    )
    |> WandererApp.Repo.all()
  end

  defp get_passages_activity(map_id, cutoff_date) do
    # Query map chain passages with time filter
    from(p in WandererApp.Api.MapChainPassages,
      join: c in assoc(p, :character),
      where:
        p.map_id == ^map_id and
          p.inserted_at > ^cutoff_date,
      group_by: [c.id],
      select: {c, count(p.id)}
    )
    |> WandererApp.Repo.all()
  end

  defp get_connections_activity(map_id, nil) do
    # Query all connection activity without time filter
    from(ua in WandererApp.Api.UserActivity,
      join: c in assoc(ua, :character),
      where:
        ua.entity_id == ^map_id and
          ua.entity_type == :map and
          ua.event_type == :map_connection_added,
      group_by: [c.id],
      select: {c, count(ua.id)}
    )
    |> WandererApp.Repo.all()
  end

  defp get_connections_activity(map_id, cutoff_date) do
    from(ua in WandererApp.Api.UserActivity,
      join: c in assoc(ua, :character),
      where:
        ua.entity_id == ^map_id and
          ua.entity_type == :map and
          ua.event_type == :map_connection_added and
          ua.inserted_at > ^cutoff_date,
      group_by: [c.id],
      select: {c, count(ua.id)}
    )
    |> WandererApp.Repo.all()
  end

  defp get_signatures_activity(map_id, nil) do
    # Query all signature activity without time filter
    from(ua in WandererApp.Api.UserActivity,
      join: c in assoc(ua, :character),
      where:
        ua.entity_id == ^map_id and
          ua.entity_type == :map and
          ua.event_type == :signatures_added,
      select: {c, ua.event_data}
    )
    |> WandererApp.Repo.all()
    |> process_signatures_data()
  end

  defp get_signatures_activity(map_id, cutoff_date) do
    from(ua in WandererApp.Api.UserActivity,
      join: c in assoc(ua, :character),
      where:
        ua.entity_id == ^map_id and
          ua.entity_type == :map and
          ua.event_type == :signatures_added and
          ua.inserted_at > ^cutoff_date,
      select: {c, ua.event_data}
    )
    |> WandererApp.Repo.all()
    |> process_signatures_data()
  end

  defp process_signatures_data(signatures_data) do
    signatures_data
    |> Enum.group_by(fn {character, _} -> character.id end)
    |> Enum.map(fn {_id, entries} -> process_character_signatures(entries) end)
  end

  defp process_character_signatures([{character, _} | _] = entries) do
    signature_count =
      entries
      |> Enum.map(fn {_, event_data} ->
        case Jason.decode(event_data) do
          {:ok, data} -> length(Map.get(data, "signatures", []))
          _ -> 0
        end
      end)
      |> Enum.sum()

    {character, signature_count}
  end
end

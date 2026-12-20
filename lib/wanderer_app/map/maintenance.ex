defmodule WandererApp.Map.Maintenance do
  @moduledoc "Session-only maintenance state and guards for an individual map."

  alias WandererApp.{Cache, Repo}

  @cache :map_maintenance_cache
  @topic "maps:maintenance"
  @default %{enabled: false, phase: :active, importer: nil, generation: 0}
  @map_key ~r/(?:^map_|^map:|^rtree:rtree_|^map_characters-|:map:)([0-9a-f-]{36})(?::|$)/i

  def status(map_id) do
    case Cachex.get(@cache, map_id) do
      {:ok, state} when is_map(state) -> state
      _ -> @default
    end
  end

  def enabled?(map_id), do: status(map_id).enabled
  def generation(map_id), do: status(map_id).generation
  def current?(map_id, generation), do: generation(map_id) == generation

  def event_current?(map_id, event) do
    not enabled?(map_id) and
      (is_nil(Map.get(event, :generation)) or current?(map_id, event.generation))
  end

  def restarting?(map_id), do: status(map_id).phase == :starting

  def importing?(map_id) do
    case status(map_id).importer do
      pid when is_pid(pid) -> Process.alive?(pid)
      _ -> false
    end
  end

  def busy?(map_id), do: status(map_id).phase in [:stopping, :starting] or importing?(map_id)
  def subscribe, do: Phoenix.PubSub.subscribe(WandererApp.PubSub, @topic)

  def enable(map_id) do
    result =
      Repo.transaction(fn ->
        exclusive_lock(map_id)

        with_lock(map_id, fn ->
          if enabled?(map_id) do
            {:error, :already_enabled}
          else
            put_status(map_id, %{
              status(map_id)
              | enabled: true,
                phase: :stopping,
                importer: nil,
                generation: generation(map_id) + 1
            })

            :ok
          end
        end)
      end)

    case result do
      {:ok, :ok} ->
        notify(map_id, true)

        result = unload(map_id)
        phase = if result == :ok, do: :paused, else: :stop_failed
        with_lock(map_id, fn -> put_status(map_id, %{status(map_id) | phase: phase}) end)
        notify(map_id)
        result

      {:ok, {:error, :already_enabled}} ->
        :ok

      error ->
        error
    end
  end

  def disable(map_id) do
    result =
      with_lock(map_id, fn ->
        cond do
          not enabled?(map_id) ->
            :already_active

          busy?(map_id) ->
            {:error, :busy}

          true ->
            put_status(map_id, %{status(map_id) | phase: :starting})
            :ok
        end
      end)

    case result do
      :ok ->
        notify(map_id)

        result =
          with :ok <- unload(map_id),
               do: WandererApp.Map.MapPoolDynamicSupervisor.start_map(map_id)

        case result do
          {:error, _} = error ->
            resume_failed(map_id)
            error

          _ ->
            :ok
        end

      :already_active ->
        :ok

      error ->
        error
    end
  end

  def resumed(map_id) do
    if restarting?(map_id) do
      Cache.insert_or_update("started_maps", [map_id], fn ids -> Enum.uniq([map_id | ids]) end)

      with_lock(map_id, fn -> put_status(map_id, %{@default | generation: generation(map_id)}) end)

      notify(map_id, true)
    end

    :ok
  end

  def resume_failed(map_id) do
    if enabled?(map_id) do
      with_lock(map_id, fn -> put_status(map_id, %{status(map_id) | phase: :paused}) end)
      notify(map_id)
    end

    :ok
  end

  def with_import(map_id, operation) do
    claim =
      with_lock(map_id, fn ->
        cond do
          not enabled?(map_id) ->
            {:error, :maintenance_required}

          busy?(map_id) or status(map_id).phase != :paused ->
            {:error, :busy}

          true ->
            put_status(map_id, %{status(map_id) | importer: self()})
            :ok
        end
      end)

    case claim do
      :ok ->
        notify(map_id)

        try do
          operation.()
        after
          with_lock(map_id, fn -> put_status(map_id, %{status(map_id) | importer: nil}) end)
          notify(map_id)
        end

      error ->
        error
    end
  end

  def import_writer?(map_id), do: status(map_id).importer == self()

  def release_import(map_id, pid) do
    with_lock(map_id, fn ->
      if status(map_id).importer == pid do
        put_status(map_id, %{status(map_id) | importer: nil})
      end
    end)

    notify(map_id)
  end

  # The shared transaction lock covers the outer transaction as well as one Ash action.
  # Enabling maintenance takes the matching exclusive lock before publishing enabled=true.
  def database_write(map_id, operation) do
    case Repo.transaction(fn ->
           Repo.query!("SELECT pg_advisory_xact_lock_shared(hashtext($1))", [map_id])

           if not operation_current?(map_id) or (enabled?(map_id) and not import_writer?(map_id)) do
             {:error,
              Ash.Error.Invalid.exception(
                errors: [
                  Ash.Error.Changes.InvalidChanges.exception(
                    message: "Map is in maintenance mode"
                  )
                ]
              )}
           else
             operation.()
           end
         end) do
      {:ok, result} -> result
      {:error, error} -> {:error, error}
    end
  end

  def runtime_write(map_id, operation) do
    with_lock(map_id, fn ->
      if runtime_allowed?(map_id) do
        operation.()
      else
        {:error, :maintenance}
      end
    end)
  end

  def with_runtime(map_id, operation) do
    key = {__MODULE__, :runtime, map_id}
    previous = Process.put(key, true)
    generation_key = {__MODULE__, :generation, map_id}
    previous_generation = Process.put(generation_key, generation(map_id))

    try do
      operation.()
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)

      if is_nil(previous_generation),
        do: Process.delete(generation_key),
        else: Process.put(generation_key, previous_generation)
    end
  end

  def runtime_allowed?(map_id),
    do:
      operation_current?(map_id) and
        (not enabled?(map_id) or Process.get({__MODULE__, :runtime, map_id}, false))

  # A task started before maintenance must also remain obsolete after the map resumes.
  def capture(map_id, operation) do
    generation = Process.get({__MODULE__, :generation, map_id}, generation(map_id))
    fn -> with_generation(map_id, generation, operation) end
  end

  def with_operation(map_id, operation), do: capture(map_id, operation).()

  def start_link(map_id, operation), do: Task.start_link(capture(map_id, operation))

  def async(map_id, operation) do
    generation = Process.get({__MODULE__, :generation, map_id}, generation(map_id))

    Task.async(fn ->
      result = with_generation(map_id, generation, operation)
      {:map_task, map_id, generation, result}
    end)
  end

  def async_stream(items, map_id, operation, opts) do
    async_by(items, fn _ -> map_id end, operation, opts)
  end

  def async_maps(map_ids, operation, opts) do
    async_by(map_ids, &Function.identity/1, operation, opts)
  end

  def async_by(items, map_id_for_item, operation, opts) do
    items
    |> Enum.map(fn item ->
      {item, capture(map_id_for_item.(item), fn -> operation.(item) end)}
    end)
    |> Task.async_stream(fn {_map_id, operation} -> operation.() end, opts)
  end

  defp with_generation(map_id, generation, operation) do
    key = {__MODULE__, :generation, map_id}
    previous = Process.put(key, generation)

    try do
      if runtime_allowed?(map_id), do: operation.(), else: {:error, :maintenance}
    after
      if is_nil(previous), do: Process.delete(key), else: Process.put(key, previous)
    end
  end

  defp operation_current?(map_id) do
    current?(map_id, Process.get({__MODULE__, :generation, map_id}, generation(map_id)))
  end

  def cache_write(key, operation) do
    case map_id_for_key(key) do
      nil -> operation.()
      map_id -> runtime_write(map_id, operation)
    end
  end

  def map_id_for_key(key) when is_binary(key) do
    case Regex.run(@map_key, key, capture: :all_but_first) do
      [map_id] -> map_id
      _ -> nil
    end
  end

  def map_id_for_key(_key), do: nil

  def cache_many_write(entries, operation) do
    ids =
      entries
      |> Enum.map(fn {key, _} -> map_id_for_key(key) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    with_locks(ids, fn ->
      allowed =
        Enum.filter(entries, fn {key, _} ->
          case map_id_for_key(key) do
            nil -> true
            map_id -> runtime_allowed?(map_id)
          end
        end)

      if allowed == [], do: :ok, else: operation.(allowed)
    end)
  end

  defp with_locks([], operation), do: operation.()

  defp with_locks([id | rest], operation),
    do: with_lock(id, fn -> with_locks(rest, operation) end)

  defp clear_runtime(map_id) do
    Cache.all(nil, select: :key)
    |> Enum.filter(&(map_id_for_key(&1) == map_id))
    |> Enum.each(&Cache.delete/1)

    :ok
  end

  defp unload(map_id) do
    with :ok <- WandererApp.Map.MapPoolDynamicSupervisor.stop_map(map_id) do
      with_runtime(map_id, fn ->
        WandererApp.Character.TrackerManager.unregister_consumer({:map, map_id})

        Cache.update("character_untrack_queue", [], fn pairs ->
          Enum.reject(pairs, fn {id, _character_id} -> id == map_id end)
        end)

        WandererApp.ExternalEvents.MapEventRelay.clear_map(map_id)
        WandererApp.ExternalEvents.SseStreamManager.pause_map(map_id)
        WandererApp.ExternalEvents.WebhookDispatcher.invalidate_cache(map_id)
        WandererApp.ExternalEvents.DiscordDispatcher.invalidate_cache(map_id, true)
        WandererApp.Map.Server.Impl.stop_map(map_id)
        clear_runtime(map_id)
      end)
    end
  rescue
    _error -> {:error, :unload_failed}
  catch
    :exit, _reason -> {:error, :unload_failed}
  end

  defp exclusive_lock(map_id),
    do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [map_id])

  defp put_status(map_id, state), do: Cachex.put!(@cache, map_id, state)

  defp notify(map_id, publish_mode? \\ false) do
    Phoenix.PubSub.broadcast(WandererApp.PubSub, @topic, %{
      event: :maintenance_status,
      map_id: map_id
    })

    if publish_mode? do
      Phoenix.PubSub.broadcast(WandererApp.PubSub, map_id, %{
        event: :maintenance,
        payload: %{enabled: enabled?(map_id)}
      })
    end
  end

  defp with_lock(map_id, operation) do
    key = {__MODULE__, :lock, map_id}

    if Process.get(key) do
      operation.()
    else
      :global.trans(
        {{__MODULE__, map_id}, self()},
        fn ->
          Process.put(key, true)

          try do
            operation.()
          after
            Process.delete(key)
          end
        end,
        [node()]
      )
    end
  end
end

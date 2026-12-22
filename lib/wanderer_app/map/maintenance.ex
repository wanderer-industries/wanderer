defmodule WandererApp.Map.Maintenance do
  @moduledoc "Session-only maintenance state and guards for an individual map."

  alias WandererApp.{Cache, Repo}
  alias WandererApp.Map.RuntimeWrites

  @cache :map_maintenance_cache
  @topic "maps:maintenance"
  @default %{enabled: false, phase: :active, importer: nil, transition: nil, generation: 0}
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

  def restarting?(map_id) do
    state = status(map_id)
    state.phase == :starting and alive?(state.transition)
  end

  def importing?(map_id) do
    case status(map_id).importer do
      pid when is_pid(pid) -> Process.alive?(pid)
      _ -> false
    end
  end

  def busy?(map_id) do
    state = status(map_id)
    (state.phase in [:stopping, :starting] and alive?(state.transition)) or alive?(state.importer)
  end

  def subscribe, do: Phoenix.PubSub.subscribe(WandererApp.PubSub, @topic)

  def paused_map_ids do
    case Cachex.keys(@cache) do
      {:ok, ids} -> Enum.filter(ids, &enabled?/1)
      _ -> []
    end
  end

  def enable(map_id) do
    case pause(map_id, false) do
      {:ok, _automatic?} -> :ok
      error -> error
    end
  end

  defp pause(map_id, reserve_import?) do
    result =
      Repo.transaction(fn ->
        exclusive_lock(map_id)

        with_lock(map_id, fn ->
          state = status(map_id)

          cond do
            busy?(map_id) ->
              {:error, :busy}

            state.enabled and state.phase == :paused ->
              :already_enabled

            true ->
              put_status(map_id, %{
                state
                | enabled: true,
                  phase: :stopping,
                  importer: if(reserve_import?, do: self(), else: nil),
                  transition: self(),
                  generation: state.generation + 1
              })

              {:pause, state.generation + 1, not state.enabled}
          end
        end)
      end)

    case result do
      {:ok, {:pause, generation, automatic?}} ->
        notify(map_id, true)
        result = with :ok <- RuntimeWrites.drain(map_id), do: unload(map_id)
        phase = if result == :ok, do: :paused, else: :stop_failed
        finish_transition(map_id, generation, phase)
        if result != :ok and reserve_import?, do: release_import(map_id, self())
        notify(map_id)
        if result == :ok, do: {:ok, automatic?}, else: result

      {:ok, :already_enabled} ->
        {:ok, false}

      {:ok, {:error, reason}} ->
        {:error, reason}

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
            state = status(map_id)

            put_status(map_id, %{
              state
              | phase: :starting,
                transition: self(),
                generation: state.generation + 1
            })

            {:start, state.generation + 1}
        end
      end)

    case result do
      {:start, generation} ->
        notify(map_id)
        restart(map_id, generation)

      :already_active ->
        :ok

      error ->
        error
    end
  end

  def resumed(map_id) do
    resumed? =
      with_lock(map_id, fn ->
        state = status(map_id)

        if state.phase == :starting and state.transition == self() and
             runtime_state_allowed?(map_id, state) do
          Cache.insert_or_update("started_maps", [map_id], fn ids -> Enum.uniq([map_id | ids]) end)

          put_status(map_id, %{@default | generation: state.generation})
          true
        else
          false
        end
      end)

    if resumed?, do: notify(map_id, true)

    :ok
  end

  def resume_failed(map_id, generation) do
    state = status(map_id)

    if state.enabled and state.transition == self() and state.generation == generation do
      finish_transition(map_id, state.generation, :paused)
      notify(map_id)
    end

    :ok
  end

  def handoff_restart(map_id, pid) do
    with_lock(map_id, fn ->
      state = status(map_id)

      if state.phase == :starting and alive?(state.transition),
        do: put_status(map_id, %{state | transition: pid})
    end)
  end

  def transition_down(map_id, pid, generation) do
    changed? =
      with_lock(map_id, fn ->
        state = status(map_id)

        if state.enabled and state.transition == pid and state.generation == generation do
          put_status(map_id, %{
            state
            | phase: :stop_failed,
              transition: nil,
              generation: generation + 1
          })

          true
        else
          false
        end
      end)

    if changed?, do: notify(map_id)
  end

  defp restart(map_id, generation) do
    result =
      with :ok <- RuntimeWrites.drain(map_id),
           :ok <- unload(map_id),
           do: WandererApp.Map.MapPoolDynamicSupervisor.start_map(map_id)

    case result do
      {:error, _} = error ->
        finish_transition(map_id, generation, :paused)
        notify(map_id)
        error

      _ ->
        :ok
    end
  rescue
    _ -> restart_failed(map_id, generation)
  catch
    :exit, _ -> restart_failed(map_id, generation)
  end

  defp restart_failed(map_id, generation) do
    finish_transition(map_id, generation, :paused)
    notify(map_id)
    {:error, :restart_failed}
  end

  defp finish_transition(map_id, generation, phase) do
    with_lock(map_id, fn ->
      state = status(map_id)

      if state.generation == generation,
        do: put_status(map_id, %{state | phase: phase, transition: nil})
    end)
  end

  defp alive?(pid) when is_pid(pid), do: Process.alive?(pid)
  defp alive?(_), do: false

  def with_import(map_id, operation) do
    if enabled?(map_id) and not busy?(map_id) and status(map_id).phase != :paused,
      do: enable(map_id)

    claim =
      with_lock(map_id, fn ->
        cond do
          not enabled?(map_id) ->
            {:error, :maintenance_required}

          (busy?(map_id) and status(map_id).importer != self()) or status(map_id).phase != :paused ->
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

  # Legacy API calls pause an active map temporarily. A manually paused map stays paused.
  def with_api_import(map_id, operation) do
    with {:ok, automatic?} <- pause(map_id, true) do
      result =
        try do
          operation.()
        after
          if import_writer?(map_id), do: release_import(map_id, self())
        end

      if automatic? do
        case disable(map_id) do
          :ok -> result
          _ -> {:error, :resume_failed}
        end
      else
        result
      end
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
    generation = generation(map_id)

    RuntimeWrites.run(
      map_id,
      fn ->
        state = status(map_id)
        state.generation == generation and runtime_state_allowed?(map_id, state)
      end,
      operation
    )
  end

  def with_runtime(map_id, operation) do
    key = {__MODULE__, :runtime, map_id}
    state = status(map_id)
    previous = Process.put(key, {state.phase, state.transition})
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

  def runtime_allowed?(map_id), do: runtime_state_allowed?(map_id, status(map_id))

  defp runtime_state_allowed?(map_id, state) do
    generation = Process.get({__MODULE__, :generation, map_id}, state.generation)
    runtime = Process.get({__MODULE__, :runtime, map_id})

    generation == state.generation and
      (not state.enabled or
         (runtime == {state.phase, state.transition} and alive?(state.transition)))
  end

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
    entries =
      Enum.filter(entries, fn {key, _} ->
        case map_id_for_key(key) do
          nil -> true
          map_id -> runtime_allowed?(map_id)
        end
      end)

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
    do: runtime_write(id, fn -> with_locks(rest, operation) end)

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

  defp put_status(map_id, state) do
    result = Cachex.put!(@cache, map_id, state)
    RuntimeWrites.track_transition(map_id, state.transition, state.generation)
    result
  end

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

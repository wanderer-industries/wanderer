defmodule WandererApp.Character.TrackerManager.Impl do
  @moduledoc """
  Implementation of the character tracker manager.

  This module manages the lifecycle of character trackers and handles:
  - Starting/stopping character tracking
  - Garbage collection of inactive trackers (5-minute timeout)
  - Processing the untrack queue (5-minute interval)
  - Re-tracking characters missing from every tracker pool (1-minute interval), e.g.
    after the tracker pool supervisor restarted and lost all pools

  ## Logging

  This module emits detailed logs for debugging character tracking issues:
  - WARNING: Unexpected states or potential issues
  - DEBUG: Start/stop tracking events, garbage collection, queue processing
  """
  require Logger

  defstruct [
    :characters,
    :opts,
    missing_from_pools: MapSet.new(),
    consumers: %{}
  ]

  @type t :: %__MODULE__{
          characters: [integer],
          opts: map,
          missing_from_pools: MapSet.t(),
          consumers: %{
            optional(term()) => %{
              monitor_ref: reference() | nil,
              monitor_pid: pid() | nil,
              character_ids: MapSet.t(binary()),
              profile: :fast | :slow
            }
          }
        }

  @check_start_queue_interval :timer.seconds(1)
  @garbage_collection_interval :timer.minutes(5)
  @untrack_characters_interval :timer.minutes(5)
  @inactive_character_timeout :timer.minutes(5)
  @verify_tracker_pools_interval :timer.minutes(1)

  @logger Application.compile_env(:wanderer_app, :logger)

  def new(), do: __struct__()
  def new(args), do: __struct__(args)

  def init(args) do
    Process.send_after(self(), :check_start_queue, @check_start_queue_interval)
    Process.send_after(self(), :garbage_collect, @garbage_collection_interval)
    Process.send_after(self(), :untrack_characters, @untrack_characters_interval)
    Process.send_after(self(), :verify_tracker_pools, @verify_tracker_pools_interval)

    Logger.debug(
      "[TrackerManager] Initialized with intervals: " <>
        "garbage_collection=#{div(@garbage_collection_interval, 60_000)}min, " <>
        "untrack=#{div(@untrack_characters_interval, 60_000)}min, " <>
        "inactive_timeout=#{div(@inactive_character_timeout, 60_000)}min"
    )

    %{
      characters: [],
      opts: args,
      consumers: %{}
    }
    |> new()
  end

  def start(state) do
    {:ok, tracked_characters} = WandererApp.Cache.lookup("tracked_characters", [])
    WandererApp.Cache.insert("tracked_characters", [])

    if length(tracked_characters) > 0 do
      Logger.debug(
        "[TrackerManager] Restoring #{length(tracked_characters)} tracked characters from cache"
      )
    end

    state = restore_page_consumers(state, tracked_characters)

    Enum.each(tracked_characters, &start_tracking(state, &1))

    state
  end

  defp restore_page_consumers(state, character_ids) do
    # Collect every cached membership before checking the page PID. If the page
    # dies during collection, we can either remove the complete set immediately
    # or monitor the complete set and let the resulting :DOWN clean it up.
    character_ids
    |> Enum.reduce(%{}, &collect_page_consumers/2)
    |> Enum.reduce(state, fn {consumer_id, consumer}, state ->
      character_ids = MapSet.to_list(consumer.character_ids)

      if local_process_alive?(consumer.monitor_pid) do
        register_consumer(
          state,
          character_ids,
          consumer_id,
          consumer.profile,
          consumer.monitor_pid
        )
      else
        Enum.each(
          character_ids,
          &update_consumer(&1, consumer_id, consumer.profile, false)
        )

        state
      end
    end)
  end

  defp collect_page_consumers(character_id, consumers) do
    case WandererApp.Character.get_character_state(character_id, false) do
      {:ok, %{consumers: character_consumers}} when is_map(character_consumers) ->
        Enum.reduce(character_consumers, consumers, fn
          {{:characters_page, pid} = consumer_id, profile}, consumers
          when is_pid(pid) and profile in [:fast, :slow] ->
            Map.update(
              consumers,
              consumer_id,
              %{character_ids: MapSet.new([character_id]), monitor_pid: pid, profile: profile},
              fn consumer ->
                %{consumer | character_ids: MapSet.put(consumer.character_ids, character_id)}
              end
            )

          _consumer, consumers ->
            consumers
        end)

      _ ->
        consumers
    end
  end

  defp local_process_alive?(pid), do: node(pid) == node() and Process.alive?(pid)

  def start_tracking(state, character_id) do
    if not WandererApp.Cache.has_key?("#{character_id}:track_requested") do
      WandererApp.Cache.insert(
        "#{character_id}:track_requested",
        true
      )

      Logger.debug(fn ->
        "[TrackerManager] Queuing character #{character_id} for tracking start"
      end)

      WandererApp.Cache.insert_or_update(
        "track_characters_queue",
        [character_id],
        fn existing ->
          [character_id | existing] |> Enum.uniq()
        end
      )
    end

    state
  end

  def stop_tracking(state, character_id) do
    state = forget_character_consumers(state, character_id)

    with {:ok, characters} <- WandererApp.Cache.lookup("tracked_characters", []),
         true <- Enum.member?(characters, character_id),
         false <- WandererApp.Cache.has_key?("#{character_id}:track_requested") do
      Logger.debug(fn ->
        "[TrackerManager] Stopping tracker for character #{character_id} - " <>
          "reason: no active maps (garbage collected after #{div(@inactive_character_timeout, 60_000)} minutes)"
      end)

      WandererApp.Cache.delete("character:#{character_id}:last_active_time")
      WandererApp.Character.delete_character_state(character_id)
      WandererApp.Character.TrackerPoolDynamicSupervisor.stop_tracking(character_id)

      :telemetry.execute(
        [:wanderer_app, :character, :tracker, :stopped],
        %{count: 1, system_time: System.system_time()},
        %{character_id: character_id, reason: :garbage_collection}
      )
    else
      {:ok, characters} when is_list(characters) ->
        Logger.debug(fn ->
          "[TrackerManager] Character #{character_id} not in tracked list, skipping stop"
        end)

      false ->
        Logger.debug(fn ->
          "[TrackerManager] Character #{character_id} has pending track request, skipping stop"
        end)

      _ ->
        :ok
    end

    WandererApp.Cache.insert_or_update(
      "tracked_characters",
      [],
      fn tracked_characters ->
        tracked_characters
        |> Enum.reject(fn c_id -> c_id == character_id end)
      end
    )

    state
  end

  def update_track_settings(state, character_id, %{map_id: map_id} = settings) do
    if WandererApp.Map.Maintenance.enabled?(map_id),
      do: state,
      else: do_update_track_settings(state, character_id, settings)
  end

  defp do_update_track_settings(
         %__MODULE__{} = state,
         character_id,
         %{
           map_id: map_id,
           track: track
         } = track_settings
       ) do
    if track do
      Logger.debug(fn ->
        "[TrackerManager] Enabling tracking for character #{character_id} on map #{map_id}"
      end)

      remove_from_untrack_queue(map_id, character_id)

      case WandererApp.Character.Tracker.update_settings(character_id, track_settings) do
        {:ok, _character_state} ->
          :ok

        {:error, :not_found} ->
          # Tracker process not running yet - this is expected during initial tracking setup
          # The tracking_start_time cache key was already set by TrackingUtils.track_character
          Logger.debug(fn ->
            "[TrackerManager] Tracker not yet running for character #{character_id} - " <>
              "tracking will be active via cache key"
          end)

        {:error, reason} ->
          Logger.warning(fn ->
            "[TrackerManager] Failed to update settings for character #{character_id}: #{inspect(reason)}"
          end)
      end
    else
      Logger.debug(fn ->
        "[TrackerManager] Queuing character #{character_id} for untracking from map #{map_id} - " <>
          "will be processed within #{div(@untrack_characters_interval, 60_000)} minutes"
      end)

      add_to_untrack_queue(map_id, character_id)
    end

    state
  end

  def add_to_untrack_queue(map_id, character_id) do
    WandererApp.Cache.insert_or_update(
      "character_untrack_queue",
      [{map_id, character_id}],
      fn untrack_queue ->
        [{map_id, character_id} | untrack_queue]
        |> Enum.uniq_by(fn {map_id, character_id} -> map_id <> character_id end)
      end
    )
  end

  def remove_from_untrack_queue(map_id, character_id) do
    WandererApp.Cache.insert_or_update(
      "character_untrack_queue",
      [],
      fn untrack_queue ->
        original_length = length(untrack_queue)

        filtered =
          untrack_queue
          |> Enum.reject(fn {m_id, c_id} -> m_id == map_id and c_id == character_id end)

        if length(filtered) < original_length do
          Logger.debug(fn ->
            "[TrackerManager] Removed character #{character_id} from untrack queue for map #{map_id} - " <>
              "character re-enabled tracking"
          end)
        end

        filtered
      end
    )
  end

  def get_characters(
        state,
        _opts \\ []
      ) do
    {:ok, characters} = WandererApp.Cache.lookup("tracked_characters", [])
    {characters, state}
  end

  def register_consumer(state, character_ids, consumer_id, profile, monitor_pid)
      when is_list(character_ids) and profile in [:fast, :slow] do
    case consumer_id do
      {:map, map_id} ->
        if WandererApp.Map.Maintenance.enabled?(map_id),
          do: state,
          else: do_register_consumer(state, character_ids, consumer_id, profile, monitor_pid)

      _ ->
        do_register_consumer(state, character_ids, consumer_id, profile, monitor_pid)
    end
  end

  defp do_register_consumer(state, character_ids, consumer_id, profile, monitor_pid) do
    character_ids = MapSet.new(character_ids)

    previous_character_ids =
      state.consumers
      |> Map.get(consumer_id, %{character_ids: MapSet.new()})
      |> Map.fetch!(:character_ids)

    consumer =
      case Map.get(state.consumers, consumer_id) do
        nil ->
          %{
            monitor_ref: maybe_monitor(monitor_pid),
            monitor_pid: monitor_pid,
            character_ids: character_ids,
            profile: profile
          }

        existing ->
          existing
          |> maybe_replace_monitor(monitor_pid)
          |> Map.merge(%{character_ids: character_ids, profile: profile})
      end

    character_ids
    |> Enum.each(fn character_id ->
      start_tracking(state, character_id)
      update_consumer(character_id, consumer_id, profile, true)
    end)

    previous_character_ids
    |> MapSet.difference(character_ids)
    |> Enum.each(&update_consumer(&1, consumer_id, profile, false))

    %{state | consumers: Map.put(state.consumers, consumer_id, consumer)}
  end

  def unregister_consumer(state, consumer_id) do
    case Map.pop(state.consumers, consumer_id) do
      {nil, _consumers} ->
        state

      {%{monitor_ref: monitor_ref, character_ids: character_ids, profile: profile}, consumers} ->
        maybe_demonitor(monitor_ref)
        Enum.each(character_ids, &update_consumer(&1, consumer_id, profile, false))
        %{state | consumers: consumers}
    end
  end

  def handle_event({ref, result}, state) do
    Process.demonitor(ref, [:flush])

    case result do
      :ok ->
        state

      {:error, :skipped} ->
        state

      {:error, error} ->
        @logger.error("#{__MODULE__} failed to process: #{inspect(error)}")
        state

      _ ->
        state
    end
  end

  def handle_info(
        :check_start_queue,
        state
      ) do
    Process.send_after(self(), :check_start_queue, @check_start_queue_interval)
    {:ok, track_characters_queue} = WandererApp.Cache.lookup("track_characters_queue", [])

    if length(track_characters_queue) > 0 do
      Logger.debug(fn ->
        "[TrackerManager] Processing start queue: #{length(track_characters_queue)} characters"
      end)
    end

    track_characters_queue
    |> Enum.each(fn character_id ->
      track_character(character_id, %{})
    end)

    state
  end

  def handle_info({:DOWN, monitor_ref, :process, _consumer_pid, _reason}, state) do
    case Enum.find(state.consumers, fn {_consumer_id, consumer} ->
           consumer.monitor_ref == monitor_ref
         end) do
      {consumer_id, _consumer} -> unregister_consumer(state, consumer_id)
      nil -> state
    end
  end

  def handle_info(
        :garbage_collect,
        state
      ) do
    Process.send_after(self(), :garbage_collect, @garbage_collection_interval)

    {:ok, characters} = WandererApp.Cache.lookup("tracked_characters", [])

    Logger.debug(fn ->
      "[TrackerManager] Running garbage collection on #{length(characters)} tracked characters"
    end)

    inactive_characters =
      characters
      |> Task.async_stream(
        fn character_id ->
          case WandererApp.Cache.lookup("character:#{character_id}:last_active_time") do
            {:ok, nil} ->
              # Character is still active (no last_active_time set)
              :skip

            {:ok, last_active_time} ->
              duration_seconds = DateTime.diff(DateTime.utc_now(), last_active_time, :second)
              duration_ms = duration_seconds * 1000

              if duration_ms > @inactive_character_timeout do
                Logger.debug(fn ->
                  "[TrackerManager] Character #{character_id} marked for garbage collection - " <>
                    "inactive for #{div(duration_seconds, 60)} minutes " <>
                    "(threshold: #{div(@inactive_character_timeout, 60_000)} minutes)"
                end)

                {:stop, character_id, duration_seconds}
              else
                :skip
              end
          end
        end,
        max_concurrency: System.schedulers_online() * 4,
        on_timeout: :kill_task,
        timeout: :timer.seconds(60)
      )
      |> Enum.reduce([], fn result, acc ->
        case result do
          {:ok, {:stop, character_id, duration}} ->
            [{character_id, duration} | acc]

          _ ->
            acc
        end
      end)

    if length(inactive_characters) > 0 do
      Logger.debug(fn ->
        "[TrackerManager] Garbage collection found #{length(inactive_characters)} inactive characters to stop"
      end)

      # Emit telemetry for garbage collection
      :telemetry.execute(
        [:wanderer_app, :character, :tracker, :garbage_collection],
        %{inactive_count: length(inactive_characters), total_tracked: length(characters)},
        %{character_ids: Enum.map(inactive_characters, fn {id, _} -> id end)}
      )
    end

    inactive_characters
    |> Enum.each(fn {character_id, _duration} ->
      Process.send_after(self(), {:stop_track, character_id}, 100)
    end)

    state
  end

  def handle_info(
        :untrack_characters,
        state
      ) do
    Process.send_after(self(), :untrack_characters, @untrack_characters_interval)

    untrack_queue = WandererApp.Cache.lookup!("character_untrack_queue", [])

    if length(untrack_queue) > 0 do
      Logger.debug(fn ->
        "[TrackerManager] Processing untrack queue: #{length(untrack_queue)} character-map pairs"
      end)
    end

    untrack_queue
    |> WandererApp.Map.Maintenance.async_by(
      fn {map_id, _character_id} -> map_id end,
      fn {map_id, character_id} ->
        Logger.debug(fn ->
          "[TrackerManager] Untracking character #{character_id} from map #{map_id} - " <>
            "reason: character no longer present on map"
        end)

        remove_from_untrack_queue(map_id, character_id)

        WandererApp.Cache.delete("map:#{map_id}:character:#{character_id}:solar_system_id")
        WandererApp.Cache.delete("map:#{map_id}:character:#{character_id}:station_id")
        WandererApp.Cache.delete("map:#{map_id}:character:#{character_id}:structure_id")

        {:ok, _character_state} =
          WandererApp.Character.Tracker.update_settings(character_id, %{
            map_id: map_id,
            track: false
          })

        {:ok, character} = WandererApp.Character.get_character(character_id)

        {:ok, _updated} =
          WandererApp.MapCharacterSettingsRepo.update(map_id, character_id, %{
            ship: character.ship,
            ship_name: character.ship_name,
            ship_item_id: character.ship_item_id,
            solar_system_id: character.solar_system_id,
            structure_id: character.structure_id,
            station_id: character.station_id
          })

        WandererApp.Map.Server.Impl.broadcast!(map_id, :untrack_character, character_id)

        # Emit telemetry for untrack event
        :telemetry.execute(
          [:wanderer_app, :character, :tracker, :untracked_from_map],
          %{system_time: System.system_time()},
          %{character_id: character_id, map_id: map_id, reason: :presence_left}
        )

        {:ok, character_id, map_id}
      end,
      max_concurrency: System.schedulers_online() * 4,
      on_timeout: :kill_task,
      timeout: :timer.seconds(30)
    )
    |> Enum.each(fn result ->
      case result do
        {:ok, {:ok, character_id, map_id}} ->
          Logger.debug(fn ->
            "[TrackerManager] Successfully untracked character #{character_id} from map #{map_id}"
          end)

        {:exit, reason} ->
          Logger.warning(fn ->
            "[TrackerManager] Untrack task exited with reason: #{inspect(reason)}"
          end)

        _ ->
          :ok
      end
    end)

    state
  end

  # A character in "tracked_characters" must be held by some tracker pool. If it is not
  # (pool crashed past restart limits and TrackerPoolSupervisor restarted with no pools),
  # nothing else re-tracks it because track_character/2 skips already tracked characters.
  # Only re-track characters missing on two consecutive checks, so an in-flight
  # {:add_tracked_id, _} cast is not mistaken for a lost character.
  def handle_info(:verify_tracker_pools, state) do
    Process.send_after(self(), :verify_tracker_pools, @verify_tracker_pools_interval)

    {:ok, characters} = WandererApp.Cache.lookup("tracked_characters", [])
    pooled = WandererApp.Character.TrackerPoolDynamicSupervisor.tracked_ids()

    missing =
      characters
      |> Enum.reject(&MapSet.member?(pooled, &1))
      |> MapSet.new()

    lost = MapSet.intersection(missing, state.missing_from_pools)

    if MapSet.size(lost) > 0 do
      Logger.warning(
        "[TrackerManager] Re-tracking #{MapSet.size(lost)} characters missing from tracker pools"
      )

      Enum.each(lost, &WandererApp.Character.TrackerPoolDynamicSupervisor.start_tracking/1)

      :telemetry.execute(
        [:wanderer_app, :character, :tracker, :pool_recovery],
        %{recovered_count: MapSet.size(lost), total_tracked: length(characters)},
        %{}
      )
    end

    %{state | missing_from_pools: MapSet.difference(missing, lost)}
  rescue
    # Registries are briefly unavailable while TrackerPoolSupervisor restarts
    error in ArgumentError ->
      Logger.warning("[TrackerManager] Tracker pool verification skipped: #{inspect(error)}")
      state
  end

  def handle_info({:stop_track, character_id}, state) do
    if not WandererApp.Cache.has_key?("character:#{character_id}:is_stop_tracking") do
      WandererApp.Cache.insert("character:#{character_id}:is_stop_tracking", true)

      Logger.debug(fn ->
        "[TrackerManager] Executing stop_track for character #{character_id}"
      end)

      stop_tracking(state, character_id)
      WandererApp.Cache.delete("character:#{character_id}:is_stop_tracking")
    else
      Logger.debug(fn ->
        "[TrackerManager] Character #{character_id} already being stopped, skipping duplicate request"
      end)
    end

    state
  end

  def track_character(character_id, opts) do
    with {:ok, characters} <- WandererApp.Cache.lookup("tracked_characters", []),
         false <- Enum.member?(characters, character_id) do
      Logger.debug(fn ->
        "[TrackerManager] Starting tracker for character #{character_id}"
      end)

      WandererApp.Cache.insert_or_update(
        "tracked_characters",
        [character_id],
        fn existing ->
          [character_id | existing] |> Enum.uniq()
        end
      )

      WandererApp.Cache.insert_or_update(
        "track_characters_queue",
        [],
        fn existing ->
          existing
          |> Enum.reject(fn c_id -> c_id == character_id end)
        end
      )

      WandererApp.Cache.delete("#{character_id}:track_requested")

      WandererApp.Character.update_character(character_id, %{online: false})

      WandererApp.Character.update_character_state(character_id, %{
        is_online: false
      })

      WandererApp.Character.TrackerPoolDynamicSupervisor.start_tracking(character_id)

      WandererApp.TaskWrapper.start_link(WandererApp.Character, :update_character_state, [
        character_id,
        %{opts: opts}
      ])

      # Emit telemetry for tracker start
      :telemetry.execute(
        [:wanderer_app, :character, :tracker, :started],
        %{count: 1, system_time: System.system_time()},
        %{character_id: character_id}
      )
    else
      true ->
        Logger.debug(fn ->
          "[TrackerManager] Character #{character_id} already being tracked"
        end)

        WandererApp.Cache.insert_or_update(
          "track_characters_queue",
          [],
          fn existing ->
            existing
            |> Enum.reject(fn c_id -> c_id == character_id end)
          end
        )

        WandererApp.Cache.delete("#{character_id}:track_requested")

      _ ->
        WandererApp.Cache.insert_or_update(
          "track_characters_queue",
          [],
          fn existing ->
            existing
            |> Enum.reject(fn c_id -> c_id == character_id end)
          end
        )

        WandererApp.Cache.delete("#{character_id}:track_requested")
    end
  end

  defp update_consumer(character_id, consumer_id, profile, track),
    do: WandererApp.Character.Tracker.update_consumer(character_id, consumer_id, profile, track)

  defp forget_character_consumers(state, character_id) do
    consumers =
      Map.new(state.consumers, fn {consumer_id, consumer} ->
        {consumer_id,
         %{consumer | character_ids: MapSet.delete(consumer.character_ids, character_id)}}
      end)

    %{state | consumers: consumers}
  end

  defp maybe_monitor(pid) when is_pid(pid), do: Process.monitor(pid)
  defp maybe_monitor(_pid), do: nil

  defp maybe_demonitor(ref) when is_reference(ref), do: Process.demonitor(ref, [:flush])
  defp maybe_demonitor(_ref), do: :ok

  defp maybe_replace_monitor(%{monitor_pid: monitor_pid} = consumer, monitor_pid), do: consumer

  defp maybe_replace_monitor(consumer, monitor_pid) do
    maybe_demonitor(consumer.monitor_ref)
    %{consumer | monitor_ref: maybe_monitor(monitor_pid), monitor_pid: monitor_pid}
  end

  def character_is_present(map_id, character_id) do
    {:ok, presence_character_ids} =
      WandererApp.Cache.lookup("map_#{map_id}:presence_character_ids", [])

    Enum.member?(presence_character_ids, character_id)
  end
end

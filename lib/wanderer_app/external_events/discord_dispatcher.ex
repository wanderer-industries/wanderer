defmodule WandererApp.ExternalEvents.DiscordDispatcher do
  @moduledoc """
  Delivers `:map_kill` events to a map's configured Discord webhook.

  A sibling of `WebhookDispatcher`, not a variant of it: Discord ignores HMAC
  signatures and the `X-Wanderer-*` headers, requires its own body shape, and
  enforces its own rate limits.

  ## Why a GenServer

  `dispatch_event/2` is a cast, matching `WebhookDispatcher`
  (`webhook_dispatcher.ex:16,42-43`). `MapEventRelay` calls it inline, and the
  work here — config lookup, system-class resolution, formatting — involves
  cache misses that hit the database. Doing that on the relay's process would
  delay SSE and generic webhook delivery for every other subscriber.

  Responsibilities here are filtering and deduplication; serialized HTTP
  delivery belongs to the per-map worker.

  ## Best-effort replay deduplication

  Killmails are marked as *attempted* before delivery is confirmed, so upstream
  replays are suppressed while those in-memory marks remain. This favors
  dropping an occasional kill over re-enqueuing uncertain delivery; the kill
  remains visible in the kills widget and on zKillboard. Marking only after
  success would still race on a crash between sending and marking.

  This is neither an at-most-once nor an exactly-once delivery guarantee.
  The worker deliberately retries transport errors: Discord may have accepted
  a post before the connection failed, and the retry can post it again.
  Cache loss/restart or expiry also permits a replay, while worker loss can
  discard queued work without clearing its dedup mark.

  `{:error, :not_running}` from the worker supervisor means nothing was
  enqueued at all: those marks are released, since no request could have gone
  out from that enqueue attempt.

  The rationale covers losses to *delivery failure* only. Kills past the
  formatter's per-event cap are never rendered into a message, so they are not
  marked at all and stay eligible if they arrive again.
  """

  use GenServer

  require Logger

  alias WandererApp.Api.MapDiscordNotification
  alias WandererApp.ExternalEvents.Discord.{EmbedFormatter, WorkerSupervisor}
  alias WandererApp.SystemClass

  @config_topic "discord_notifications:config"
  @cache :discord_notification_cache
  @dedup_cache :discord_dedup_cache
  # Comfortably longer than any plausible upstream replay window, matching the
  # 24h TTLs already used for kill caches.
  @dedup_ttl :timer.hours(24)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Phoenix.PubSub.subscribe(WandererApp.PubSub, @config_topic)
    {:ok, %{}}
  end

  @doc """
  Entry point called by `MapEventRelay` for every external event.

  A cast: the relay must never block on Discord-side work.
  """
  @spec dispatch_event(map_id :: String.t(), struct()) :: :ok
  def dispatch_event(map_id, event) do
    GenServer.cast(__MODULE__, {:dispatch_event, map_id, event})
  end

  @doc """
  Posts a fixed sample message so a user can confirm their webhook works.
  Routed through the same worker so it cannot jump the queue.

  Reports *configuration* errors synchronously: the global kill-switch being
  off (`:notifications_disabled`) and the map having no Discord config
  (`:not_configured`) are both resolved before returning.

  Delivery success is **not** awaited. The final hop is `Worker.enqueue/3`, a
  cast, so `:ok` means "submitted for delivery", not an acknowledgement from
  the worker or Discord. A worker can exit between lookup and cast, and a
  dead or revoked webhook URL still returns `:ok` here and surfaces later as a
  failure recorded on the notification record (`last_error`,
  `consecutive_failures`). UI built on this must not promise the user that the
  message arrived.
  """
  @spec send_test_message(map_id :: String.t()) ::
          :ok | {:error, :notifications_disabled | :not_configured | term()}
  def send_test_message(map_id) do
    # Checked here rather than inside the worker: when the gate is off the
    # worker supervisor and its Registry are not running at all, so calling
    # into them would crash the caller (the LiveView).
    if enabled_globally?() do
      case fetch_config(map_id) do
        {:ok, notification} ->
          message = %{
            "content" => "Wanderer test message — Discord kill notifications are configured."
          }

          case WorkerSupervisor.deliver(map_id, notification.id, [message]) do
            :ok ->
              :ok

            # The gate read as on, but the worker tree is not up (e.g. the app
            # was started with webhooks disabled and the config flipped since).
            # Report it rather than claiming the test message was sent.
            {:error, :not_running} ->
              {:error, :notifications_disabled}

            {:error, reason} ->
              {:error, reason}
          end

        error ->
          error
      end
    else
      {:error, :notifications_disabled}
    end
  end

  @doc """
  Drops the cached config for a map after its record changes.

  The write may happen on a different node from the map's dispatcher. Clear
  locally before returning and publish the invalidation to the other nodes.
  """
  def invalidate_cache(map_id, stop_worker? \\ false) do
    clear_local_config(map_id, stop_worker?)

    Phoenix.PubSub.broadcast(
      WandererApp.PubSub,
      @config_topic,
      {:discord_notification_config_changed, map_id, stop_worker?}
    )

    :ok
  end

  defp clear_local_config(map_id, stop_worker?) do
    Cachex.del(@cache, map_id)
    if stop_worker?, do: WorkerSupervisor.stop_worker(map_id)
    :ok
  rescue
    # Writes can run before the optional delivery infrastructure starts.
    _ -> :ok
  end

  @impl true
  def handle_cast({:dispatch_event, map_id, event}, state) do
    if WandererApp.Map.Maintenance.event_current?(map_id, event), do: do_dispatch(map_id, event)
    {:noreply, state}
  end

  @impl true
  def handle_info({:discord_notification_config_changed, map_id, stop_worker?}, state) do
    clear_local_config(map_id, stop_worker?)
    {:noreply, state}
  end

  def handle_info(msg, state) do
    Logger.debug(fn -> "[Discord] dispatcher received unexpected message: #{inspect(msg)}" end)
    {:noreply, state}
  end

  defp do_dispatch(map_id, %{type: :map_kill, payload: payload}) do
    # Each gate carries its own reason so the `else` below can say which one
    # dropped the event. A bare `false` from three different checks is what
    # made "no notification appeared" undiagnosable without a console session.
    with true <- enabled_globally?() || {:drop, :globally_disabled},
         {:ok, notification} <- fetch_config(map_id),
         true <- notification.enabled? || {:drop, :config_disabled},
         {:ok, system_id, killmails} <- extract_kills(payload),
         :ok <- system_allowed(notification, system_id),
         [_ | _] = fresh <- reject_duplicates(map_id, killmails) do
      system_name = system_name(system_id)

      # Only the kills the formatter will actually render are marked. Kills past
      # its per-event cap are never turned into a message, so marking them would
      # burn them for the full dedup TTL without ever sending them — a loss to a
      # formatting cap, which the delivery-loss tradeoff does not cover. Derived
      # from the formatter's own constant so the two cannot drift apart.
      #
      # `fresh` (not `formatted`) is still handed to format_batch/2 so it can
      # count the overflow and append its "…and N more kills not shown." line.
      formatted = Enum.take(fresh, EmbedFormatter.max_kills_per_event())

      # Marked before delivery to suppress upstream replays, not retries of
      # an uncertain HTTP outcome. See the best-effort tradeoff above.
      mark_attempted(map_id, formatted)

      fresh
      |> EmbedFormatter.format_batch(system_name)
      |> then(&WorkerSupervisor.deliver(map_id, notification.id, &1))
      |> handle_delivery_result(map_id, formatted)

      :ok
    else
      reason -> log_drop(map_id, reason)
    end
  end

  defp do_dispatch(_map_id, _event), do: :ok

  # Every path that declines to send says so. Debug level: on a busy instance
  # most events are legitimately filtered, so this is opt-in noise, not a
  # warning. Returns :ok to preserve the caller's contract.
  defp log_drop(map_id, reason) do
    Logger.debug(fn ->
      "[Discord] map #{map_id}: no notification sent, #{explain_drop(reason)}"
    end)

    :ok
  end

  defp explain_drop({:drop, :globally_disabled}),
    do: "webhooks are disabled on this server (WANDERER_WEBHOOKS_ENABLED)"

  defp explain_drop({:error, :not_configured}), do: "the map has no Discord configuration"
  defp explain_drop({:drop, :config_disabled}), do: "the configuration is disabled"
  defp explain_drop(:skip), do: "the event carries no killmails"
  defp explain_drop({:drop, :no_system}), do: "the event carries no solar system id"

  defp explain_drop({:drop, {:system_excluded, system_id}}),
    do: "system #{system_id} is on the excluded list"

  defp explain_drop({:drop, {:not_wormhole, system_id}}),
    do: "system #{system_id} is not wormhole space and wh_only is on"

  defp explain_drop([]), do: "every killmail in the batch was already attempted"
  defp explain_drop(other), do: "unrecognised reason: #{inspect(other)}"

  defp handle_delivery_result(:ok, map_id, fresh) do
    :telemetry.execute(
      [:wanderer_app, :discord_dispatcher, :dispatched],
      %{count: length(fresh)},
      %{map_id: map_id}
    )
  end

  # Nothing was enqueued, so no duplicate is possible: release the dedup marks
  # so a later event carrying these kills can still be delivered once the
  # worker tree is up. Not logged at warning level — the kill-switch being off
  # is a normal configuration, not a failure.
  defp handle_delivery_result({:error, :not_running}, map_id, fresh) do
    unmark(map_id, fresh)

    Logger.debug(fn ->
      "[Discord] worker infrastructure not running; dropped #{length(fresh)} kills for map #{map_id}"
    end)

    emit_not_delivered(map_id, fresh, :not_running)
  end

  defp handle_delivery_result({:error, reason}, map_id, fresh) do
    Logger.warning("[Discord] delivery enqueue failed for map #{map_id}: #{inspect(reason)}")
    emit_not_delivered(map_id, fresh, reason)
  end

  defp emit_not_delivered(map_id, fresh, reason) do
    :telemetry.execute(
      [:wanderer_app, :discord_dispatcher, :not_delivered],
      %{count: length(fresh)},
      %{map_id: map_id, reason: reason}
    )
  end

  defp enabled_globally?, do: WandererApp.Env.webhooks_enabled?()

  defp fetch_config(map_id) do
    case Cachex.get(@cache, map_id) do
      {:ok, nil} ->
        load_and_cache(map_id)

      {:ok, :none} ->
        {:error, :not_configured}

      {:ok, notification} ->
        {:ok, notification}

      _ ->
        load_and_cache(map_id)
    end
  end

  defp load_and_cache(map_id) do
    case MapDiscordNotification.by_map(map_id) do
      {:ok, notification} when not is_nil(notification) ->
        WandererApp.Map.Maintenance.runtime_write(map_id, fn ->
          Cachex.put(@cache, map_id, notification)
        end)

        {:ok, notification}

      _ ->
        # Cache the negative result too, so busy unconfigured maps do not
        # hit the database on every killmail.
        WandererApp.Map.Maintenance.runtime_write(map_id, fn ->
          Cachex.put(@cache, map_id, :none)
        end)

        {:error, :not_configured}
    end
  end

  # Only killmail batches are interesting; `:kill_count` updates carry no
  # killmails and would be noise in a channel.
  defp extract_kills(%{"type" => :killmail_update} = payload) do
    case {payload["solar_system_id"], payload["killmails"]} do
      # Without the system id there is nothing to filter on and nothing to name:
      # wh_only would drop it as "not wormhole space" (misleading), and with
      # wh_only off it would render an embed for a nil system.
      {nil, _} -> {:drop, :no_system}
      {system_id, [_ | _] = kills} -> {:ok, system_id, kills}
      _ -> :skip
    end
  end

  defp extract_kills(_), do: :skip

  # Returns the specific reason rather than a boolean: "excluded by the user"
  # and "filtered by wh_only" are the two most likely explanations for a
  # missing notification and must be distinguishable in the log.
  defp system_allowed(notification, system_id) do
    cond do
      system_id in (notification.excluded_systems || []) ->
        {:drop, {:system_excluded, system_id}}

      notification.wh_only and not SystemClass.wormhole_system?(system_id) ->
        {:drop, {:not_wormhole, system_id}}

      true ->
        :ok
    end
  end

  defp reject_duplicates(map_id, killmails) do
    Enum.reject(killmails, fn kill ->
      case Cachex.exists?(@dedup_cache, dedup_key(map_id, kill)) do
        {:ok, true} -> true
        _ -> false
      end
    end)
  end

  # Records that we have *attempted* this killmail, not that Discord accepted
  # it. The name distinguishes replay suppression from delivery confirmation.
  defp mark_attempted(map_id, killmails) do
    Enum.each(killmails, fn kill ->
      Cachex.put(@dedup_cache, dedup_key(map_id, kill), true, ttl: @dedup_ttl)
    end)
  end

  defp unmark(map_id, killmails) do
    Enum.each(killmails, fn kill -> Cachex.del(@dedup_cache, dedup_key(map_id, kill)) end)
  end

  defp dedup_key(map_id, kill), do: "#{map_id}:#{kill["killmail_id"]}"

  defp system_name(system_id) do
    case WandererApp.CachedInfo.get_system_static_info(system_id) do
      {:ok, %{solar_system_name: name}} -> name
      _ -> nil
    end
  end
end

defmodule WandererApp.Application do
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
    # Skip test mocks setup - handled in test helper if needed

    # Core children that must always start
    core_children = [
      WandererApp.PromEx,
      WandererAppWeb.Telemetry,
      WandererApp.Vault,
      WandererApp.Repo,
      {Phoenix.PubSub, name: WandererApp.PubSub, adapter_name: Phoenix.PubSub.PG2},
      # Multiple Finch pools for different services to prevent connection pool exhaustion
      # ESI Character Tracking pool - high capacity for bulk character operations
      {
        Finch,
        name: WandererApp.Finch.ESI.CharacterTracking,
        pools: %{
          default: [
            size: Application.get_env(:wanderer_app, :finch_esi_character_pool_size, 100),
            count: Application.get_env(:wanderer_app, :finch_esi_character_pool_count, 4)
          ]
        }
      },
      # ESI General pool - standard capacity for general ESI operations
      {
        Finch,
        name: WandererApp.Finch.ESI.General,
        pools: %{
          default: [
            size: Application.get_env(:wanderer_app, :finch_esi_general_pool_size, 50),
            count: Application.get_env(:wanderer_app, :finch_esi_general_pool_count, 4)
          ]
        }
      },
      # Webhooks pool - isolated from ESI rate limits
      {
        Finch,
        name: WandererApp.Finch.Webhooks,
        pools: %{
          default: [
            size: Application.get_env(:wanderer_app, :finch_webhooks_pool_size, 25),
            count: Application.get_env(:wanderer_app, :finch_webhooks_pool_count, 2)
          ]
        }
      },
      # Discord pool - isolated so a slow Discord cannot exhaust shared pools
      {
        Finch,
        name: WandererApp.Finch.Discord,
        pools: %{
          default: [
            size: Application.get_env(:wanderer_app, :finch_discord_pool_size, 10),
            count: Application.get_env(:wanderer_app, :finch_discord_pool_count, 1)
          ]
        }
      },
      # Default pool - everything else (email, license manager, etc.)
      {
        Finch,
        name: WandererApp.Finch,
        pools: %{
          default: [
            size: Application.get_env(:wanderer_app, :finch_default_pool_size, 25),
            count: Application.get_env(:wanderer_app, :finch_default_pool_count, 2)
          ]
        }
      },
      WandererApp.Cache,
      WandererApp.Map.RuntimeWrites,
      {Task.Supervisor, name: WandererApp.Map.ImportTaskSupervisor},
      Supervisor.child_spec({Cachex, name: :map_maintenance_cache},
        id: :map_maintenance_cache_worker
      ),
      Supervisor.child_spec({Cachex, name: :api_cache, default_ttl: :timer.hours(1)},
        id: :api_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :esi_auth_cache, default_ttl: :timer.minutes(30)},
        id: :esi_auth_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :system_static_info_cache, default_ttl: :timer.hours(4)},
        id: :system_static_info_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :ship_types_cache, default_ttl: :timer.hours(4)},
        id: :ship_types_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :character_cache, default_ttl: :timer.hours(1)},
        id: :character_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :acl_cache, default_ttl: :timer.hours(1)},
        id: :acl_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :map_cache},
        id: :map_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :map_pool_cache},
        id: :map_pool_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :map_state_cache},
        id: :map_state_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :character_state_cache, default_ttl: :timer.hours(1)},
        id: :character_state_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :tracked_characters},
        id: :tracked_characters_cache_worker
      ),
      Supervisor.child_spec(
        {Cachex, name: :wanderer_app_cache, default_ttl: :timer.hours(1)},
        id: :wanderer_app_cache_worker
      ),
      # Cache for webhook subscriptions - 5 minute TTL to reduce DB load
      Supervisor.child_spec(
        {Cachex, name: :webhook_subscriptions_cache, default_ttl: :timer.minutes(5)},
        id: :webhook_subscriptions_cache_worker
      ),
      # Cache for per-map Discord notification config - 5 minute TTL
      Supervisor.child_spec(
        {Cachex, name: :discord_notification_cache, default_ttl: :timer.minutes(5)},
        id: :discord_notification_cache_worker
      ),
      # Dedup marks for {map_id, killmail_id} - 24h, matching kill cache TTLs
      Supervisor.child_spec(
        {Cachex, name: :discord_dedup_cache, default_ttl: :timer.hours(24)},
        id: :discord_dedup_cache_worker
      ),
      {Registry, keys: :unique, name: WandererApp.Character.TrackerRegistry},
      {PartitionSupervisor,
       child_spec: DynamicSupervisor, name: WandererApp.Character.DynamicSupervisors},
      WandererAppWeb.PresenceGracePeriodManager,
      WandererAppWeb.Presence,
      {Task.Supervisor, name: WandererApp.TaskSupervisor},
      WandererAppWeb.Endpoint
    ]

    # Children that should only start in non-test environments
    runtime_children =
      if Application.get_env(:wanderer_app, :environment) == :test do
        []
      else
        security_audit_children =
          if Application.get_env(:wanderer_app, WandererApp.SecurityAudit, [])
             |> Keyword.get(:async, false) do
            [WandererApp.SecurityAudit.AsyncProcessor]
          else
            []
          end

        [
          WandererApp.Esi.InitClientsTask,
          WandererApp.Scheduler,
          WandererApp.Server.ServerStatusTracker,
          WandererApp.Server.TheraDataFetcher,
          WandererApp.Server.TurnurDataFetcher,
          {WandererApp.Character.TrackerPoolSupervisor, []},
          {WandererApp.Map.MapPoolSupervisor, []},
          WandererApp.Character.TrackerManager,
          WandererApp.Map.Manager
        ] ++ security_audit_children
      end

    children =
      core_children ++
        runtime_children ++
        [WandererApp.PublicStats] ++
        maybe_start_corp_wallet_tracker(WandererApp.Env.map_subscriptions_enabled?()) ++
        maybe_start_kills_services() ++
        maybe_start_external_events_services()

    opts = [strategy: :one_for_one, name: WandererApp.Supervisor]

    Supervisor.start_link(children, opts)
    |> case do
      {:ok, _pid} = ok ->
        # Attach telemetry handler for database pool monitoring
        # :telemetry.attach(
        #   "wanderer-db-pool-handler",
        #   [:wanderer_app, :repo, :query],
        #   &WandererApp.Tracker.handle_pool_query/4,
        #   nil
        # )

        ok

      {:error, info} = e ->
        Logger.error("Failed to start application: #{inspect(info)}")
        e
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    WandererAppWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp maybe_start_corp_wallet_tracker(true) do
    # Don't start corp wallet tracker in test environment
    if Application.get_env(:wanderer_app, :environment) == :test do
      []
    else
      [WandererApp.StartCorpWalletTrackerTask]
    end
  end

  defp maybe_start_corp_wallet_tracker(_), do: []

  defp maybe_start_kills_services do
    # Don't start kills services in test environment
    if Application.get_env(:wanderer_app, :environment) == :test do
      []
    else
      wanderer_kills_enabled =
        Application.get_env(:wanderer_app, :wanderer_kills_service_enabled, false)

      if wanderer_kills_enabled in [true, "true"] do
        Logger.info("Starting WandererKills service integration...")

        [
          WandererApp.Kills.Supervisor,
          WandererApp.Map.ZkbDataFetcher
        ]
      else
        []
      end
    end
  end

  defp maybe_start_external_events_services do
    # Don't start external events in test environment
    if Application.get_env(:wanderer_app, :environment) == :test do
      []
    else
      external_events_config = Application.get_env(:wanderer_app, :external_events, [])
      sse_enabled = WandererApp.Env.sse_enabled?()
      webhooks_enabled = external_events_config[:webhooks_enabled] || false

      webhook_services =
        if webhooks_enabled do
          Logger.info("Starting webhook dispatcher...")

          [
            WandererApp.ExternalEvents.WebhookDispatcher,
            # Supervisor before the dispatcher that routes work into it, so the
            # first event does not find the worker tree missing.
            WandererApp.ExternalEvents.Discord.WorkerSupervisor,
            WandererApp.ExternalEvents.DiscordDispatcher
          ]
        else
          []
        end

      sse_services =
        if sse_enabled do
          Logger.info("Starting SSE stream manager...")
          [WandererApp.ExternalEvents.SseStreamManager]
        else
          []
        end

      relay =
        if sse_enabled || webhooks_enabled do
          Logger.info("Starting external events system...")
          # Started last: it produces the events every service above consumes,
          # and dispatch is a cast, so anything emitted before its consumers are
          # registered is silently dropped.
          [WandererApp.ExternalEvents.MapEventRelay]
        else
          []
        end

      webhook_services ++ sse_services ++ relay
    end
  end
end

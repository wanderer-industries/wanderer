defmodule WandererApp.Api.Map do
  @moduledoc false

  use Ash.Resource,
    domain: WandererApp.Api,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshJsonApi.Resource],
    authorizers: [Ash.Policy.Authorizer]

  alias Ash.Resource.Change.Builtins

  require Logger

  policies do
    bypass WandererApp.Api.Policies.MapScoped.trusted() do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if WandererApp.Api.Policies.MapScoped.in_token_map([:id])
    end

    policy action_type(:create) do
      forbid_if always()
    end

    # Filter check rather than a SimpleCheck; see map_connection.ex for why.
    policy action_type([:update, :destroy]) do
      authorize_if WandererApp.Api.Policies.MapScoped.in_token_map([:id])
    end
  end

  changes do
    change {WandererApp.Api.Changes.RequireMapAvailable, via: :self},
      on: [:create, :update, :destroy]
  end

  postgres do
    repo(WandererApp.Repo)
    table("maps_v1")

    # This value is injected verbatim into generated migrations. It must be
    # Elixir source for a list of strings: `'{wormholes}'` is a charlist, which
    # generated a default of the character codes of the literal "{wormholes}".
    migration_defaults scopes: ~s(["wormholes"])

    references do
      # Deleting a source map unsubscribes its subscribers rather than
      # cascading the delete into unrelated maps.
      reference :intel_source_map, on_delete: :nilify
    end
  end

  json_api do
    type "maps"

    # Include relationships for compound documents
    includes([
      :owner,
      :characters,
      :acls
    ])

    # Enable filtering and sorting
    derive_filter?(true)
    derive_sort?(true)

    # Routes configuration
    routes do
      base("/maps")
      get(:by_slug, route: "/:slug")
      # index :read
      post(:new)
      patch(:update)
      delete(:destroy)

      # Custom action for map duplication
      # post(:duplicate, route: "/:id/duplicate")
    end
  end

  code_interface do
    define(:available, action: :available)
    define(:get_map_by_slug, action: :by_slug, args: [:slug])
    define(:by_api_key, action: :by_api_key, args: [:api_key])
    define(:new, action: :new)
    define(:create, action: :create)
    define(:update, action: :update)
    define(:update_acls, action: :update_acls)
    define(:update_hubs, action: :update_hubs)
    define(:update_options, action: :update_options)
    define(:assign_owner, action: :assign_owner)
    define(:mark_as_deleted, action: :mark_as_deleted)
    define(:update_api_key, action: :update_api_key)
    define(:toggle_webhooks, action: :toggle_webhooks)
    define(:toggle_sse, action: :toggle_sse)

    define(:by_id,
      get_by: [:id],
      action: :read
    )

    define(:duplicate, action: :duplicate)
    define(:admin_all, action: :admin_all)
    define(:restore, action: :restore)
    define(:set_intel_source_map, action: :set_intel_source_map)
    define(:intel_subscribers_of, action: :intel_subscribers_of, args: [:source_map_id])
  end

  calculations do
    calculate :user_permissions, :integer, {WandererApp.Api.Calculations.CalcMapPermissions, []}
    calculate :balance, :float, expr(transactions_amount_in - transactions_amount_out)
  end

  aggregates do
    sum :transactions_amount_in, :transactions, :amount do
      default 0.0
      filter type: :in
    end

    sum :transactions_amount_out, :transactions, :amount do
      default 0.0
      filter type: :out
    end
  end

  actions do
    defaults [:create, :read]

    # Promoted out of `defaults` only to hang an after_transaction hook on it;
    # the action is otherwise the stock primary destroy.
    destroy :destroy do
      primary? true
      require_atomic? false

      change after_transaction(&__MODULE__.after_destroy/3)
    end

    read :by_slug do
      get? true
      argument :slug, :string, allow_nil?: false

      filter expr(slug == ^arg(:slug))
    end

    read :by_api_key do
      get? true
      argument :api_key, :string, allow_nil?: false

      prepare WandererApp.Api.Preparations.SecureApiKeyLookup
    end

    read :available do
      prepare WandererApp.Api.Preparations.FilterMapsByRoles
    end

    # Maps that use the given map as their intel source. Used to refuse making a
    # map a subscriber while it is itself somebody's source, which would create
    # an A->B->C chain. Chains are not safe: the six system intel fields are
    # copied verbatim with no provenance marker, so A's intel would reach C
    # whose admin never had access to A.
    read :intel_subscribers_of do
      argument :source_map_id, :uuid, allow_nil?: false

      # Soft-deleted maps are excluded: they have no running map server and so
      # sync nothing, but their intel_source_map_id is left set by
      # mark_as_deleted. Counting them would block a subscription for a reason
      # the admin cannot see or undo.
      filter expr(intel_source_map_id == ^arg(:source_map_id) and deleted != true)
    end

    read :admin_all do
      # Admin-only action that bypasses FilterMapsByRoles
      # Returns ALL maps including soft-deleted ones with owner and ACLs loaded
      prepare build(load: [:owner, :acls])
    end

    create :new do
      accept [
        :name,
        :slug,
        :description,
        :scope,
        :scopes,
        :only_tracked_characters,
        :owner_id,
        :sse_enabled
      ]

      primary?(true)
      argument :create_default_acl, :boolean, allow_nil?: true
      argument :acls, {:array, :uuid}, allow_nil?: true
      argument :acls_text_input, :string, allow_nil?: true
      argument :scope_text_input, :string, allow_nil?: true
      argument :acls_empty_selection, :string, allow_nil?: true
      change manage_relationship(:acls, type: :append_and_remove)
      change WandererApp.Api.Changes.SlugifyName
      validate present(:owner_id), message: "Map owner is required"
    end

    update :update do
      primary? true
      require_atomic? false

      accept [
        :name,
        :slug,
        :description,
        :scope,
        :scopes,
        :only_tracked_characters,
        :owner_id,
        :sse_enabled
      ]

      argument :owner_id_text_input, :string, allow_nil?: true
      argument :acls_text_input, :string, allow_nil?: true
      argument :scope_text_input, :string, allow_nil?: true
      argument :acls_empty_selection, :string, allow_nil?: true
      argument :acls, {:array, :uuid}, allow_nil?: true

      change manage_relationship(:acls,
               on_lookup: :relate,
               on_no_match: :create,
               on_missing: :unrelate
             )

      change WandererApp.Api.Changes.SlugifyName

      # Validate subscription when enabling SSE
      validate &validate_sse_subscription/2
    end

    update :update_acls do
      require_atomic? false

      argument :acls, {:array, :uuid} do
        allow_nil? false
      end

      change manage_relationship(:acls, type: :append_and_remove)
    end

    update :assign_owner do
      accept [:owner_id]
      require_atomic? false
    end

    update :update_hubs do
      accept [:hubs]
      require_atomic? false
    end

    update :update_options do
      accept [:options]
      require_atomic? false
    end

    update :set_intel_source_map do
      accept [:intel_source_map_id]
      require_atomic? false

      validate fn changeset, _context ->
        source_id = Ash.Changeset.get_attribute(changeset, :intel_source_map_id)
        map_id = changeset.data.id

        if source_id != nil and source_id == map_id do
          {:error, field: :intel_source_map_id, message: "a map cannot be its own intel source"}
        else
          :ok
        end
      end
    end

    update :mark_as_deleted do
      accept([])
      require_atomic? false

      change(set_attribute(:deleted, true))
      # This soft delete, not the hard :destroy action, is the path users
      # actually take (maps_live.ex, admin_maps_live.ex) — see after_destroy/3.
      change after_transaction(&__MODULE__.after_destroy/3)
    end

    update :restore do
      # Admin-only action to restore a soft-deleted map
      accept([])
      require_atomic? false

      change(set_attribute(:deleted, false))
    end

    update :update_api_key do
      accept [:public_api_key]
      require_atomic? false
    end

    update :toggle_webhooks do
      accept [:webhooks_enabled]
      require_atomic? false

      change after_action(fn _changeset, record, _context ->
               WandererApp.Map.update_webhooks_enabled(record.id, record.webhooks_enabled)
               {:ok, record}
             end)
    end

    update :toggle_sse do
      require_atomic? false
      accept [:sse_enabled]

      # Validate subscription when enabling SSE
      validate &validate_sse_subscription/2

      change after_action(fn _changeset, record, _context ->
               WandererApp.Map.update_sse_enabled(record.id, record.sse_enabled)
               {:ok, record}
             end)
    end

    create :duplicate do
      accept [:name, :description, :scope, :scopes, :only_tracked_characters]
      argument :source_map_id, :uuid, allow_nil?: false
      argument :copy_acls, :boolean, default: true
      argument :copy_user_settings, :boolean, default: true
      argument :copy_signatures, :boolean, default: true

      # Set defaults from source map before creation
      change fn changeset, context ->
        source_map_id = Ash.Changeset.get_argument(changeset, :source_map_id)

        case WandererApp.Api.Map.by_id(source_map_id) do
          {:ok, source_map} ->
            # Use provided description or fall back to source map description
            description =
              Ash.Changeset.get_attribute(changeset, :description) || source_map.description

            # Use provided scopes or fall back to source map scopes
            scopes =
              Ash.Changeset.get_attribute(changeset, :scopes) || source_map.scopes

            changeset
            |> Ash.Changeset.change_attribute(:description, description)
            |> Ash.Changeset.change_attribute(:scope, source_map.scope)
            |> Ash.Changeset.change_attribute(:scopes, scopes)
            |> Ash.Changeset.change_attribute(
              :only_tracked_characters,
              source_map.only_tracked_characters
            )
            |> Ash.Changeset.change_attribute(:owner_id, context.actor.id)
            |> Ash.Changeset.change_attribute(
              :slug,
              generate_unique_slug(Ash.Changeset.get_attribute(changeset, :name))
            )

          {:error, _} ->
            Ash.Changeset.add_error(changeset,
              field: :source_map_id,
              message: "Source map not found"
            )
        end
      end

      # Copy related data after creation
      change Builtins.after_action(fn changeset, new_map, context ->
               source_map_id = Ash.Changeset.get_argument(changeset, :source_map_id)
               copy_acls = Ash.Changeset.get_argument(changeset, :copy_acls)
               copy_user_settings = Ash.Changeset.get_argument(changeset, :copy_user_settings)
               copy_signatures = Ash.Changeset.get_argument(changeset, :copy_signatures)

               case WandererApp.Map.Operations.Duplication.duplicate_map(
                      source_map_id,
                      new_map,
                      copy_acls: copy_acls,
                      copy_user_settings: copy_user_settings,
                      copy_signatures: copy_signatures
                    ) do
                 {:ok, _result} ->
                   {:ok, new_map}

                 {:error, error} ->
                   {:error, error}
               end
             end)
    end
  end

  @doc false
  def after_destroy(_changeset, {:error, _} = result, _context), do: result

  # Wired to both the hard `:destroy` action and the soft-delete
  # `:mark_as_deleted` action — the latter is the path actual users take
  # (maps_live.ex, admin_maps_live.ex), and neither leaves Discord's cache or
  # delivery worker cleaned up on its own.
  def after_destroy(changeset, result, _context) do
    # Only the hard :destroy actually removes the row: map_discord_notifications_v1
    # has `reference :map, on_delete: :delete`, so on that path its rows are
    # removed by the database cascade and MapDiscordNotification's own
    # after_destroy/3 never runs — its cache entry and delivery worker would
    # survive the map otherwise. :mark_as_deleted never touches that row at
    # all, so the same cleanup is needed there too. Both helpers tolerate a
    # cache or registry that was never started.
    #
    # after_transaction, for the commit-window race documented in
    # map_discord_notification.ex. It yields `:ok` or `{:ok, record}` depending
    # on the action, so the id comes from the changeset either way.
    map_id = changeset.data.id

    WandererApp.ExternalEvents.DiscordDispatcher.invalidate_cache(map_id, true)
    result
  end

  # Generate a unique slug from map name
  defp generate_unique_slug(name) do
    base_slug =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9\s-]/, "")
      |> String.replace(~r/\s+/, "-")
      |> String.trim("-")

    # Add timestamp to ensure uniqueness
    timestamp = System.system_time(:millisecond) |> Integer.to_string()
    "#{base_slug}-#{timestamp}"
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
      constraints trim?: false, max_length: 20, min_length: 3, allow_empty?: false
    end

    attribute :slug, :string do
      allow_nil? false
      public? true
      constraints trim?: false, max_length: 40, min_length: 3, allow_empty?: false
    end

    attribute :description, :string do
      public? true
    end

    attribute :personal_note, :string do
      public? true
    end

    attribute :public_api_key, :string do
      allow_nil? true
    end

    attribute :hubs, {:array, :string} do
      allow_nil?(true)

      default([])
    end

    attribute :scope, :atom do
      default "wormholes"
      public? true

      constraints(
        one_of: [
          :wormholes,
          :stargates,
          :none,
          :all
        ]
      )

      allow_nil?(false)
    end

    attribute :deleted, :boolean do
      default(false)
      allow_nil?(true)
    end

    attribute :only_tracked_characters, :boolean do
      default(false)
      allow_nil?(true)
    end

    attribute :options, :string do
      allow_nil? true
    end

    attribute :webhooks_enabled, :boolean do
      default(false)
      allow_nil?(false)
      public?(true)
    end

    attribute :sse_enabled, :boolean do
      default(false)
      allow_nil?(false)
      public?(true)
    end

    attribute :scopes, {:array, :atom} do
      default([:wormholes])
      allow_nil?(true)
      public?(true)

      constraints(
        items: [
          one_of: [
            :wormholes,
            :hi,
            :low,
            :null,
            :pochven
          ]
        ]
      )
    end

    create_timestamp(:inserted_at)
    update_timestamp(:updated_at)
  end

  identities do
    identity :unique_slug, [:slug]
    identity :unique_public_api_key, [:public_api_key]
  end

  relationships do
    belongs_to :owner, WandererApp.Api.Character do
      attribute_writable? true
      public? true
    end

    many_to_many :characters, WandererApp.Api.Character do
      through WandererApp.Api.MapCharacterSettings
      source_attribute_on_join_resource :map_id
      destination_attribute_on_join_resource :character_id
      public? true
    end

    many_to_many :acls, WandererApp.Api.AccessList do
      through WandererApp.Api.MapAccessList
      source_attribute_on_join_resource :map_id
      destination_attribute_on_join_resource :access_list_id
      public? true
    end

    has_many :transactions, WandererApp.Api.MapTransaction do
      public? false
    end

    belongs_to :intel_source_map, WandererApp.Api.Map do
      attribute_writable? true
      public? true
      allow_nil? true
    end

    has_many :intel_subscriber_maps, WandererApp.Api.Map do
      destination_attribute :intel_source_map_id
      public? false
    end
  end

  # SSE Subscription Validation
  #
  # This validation ensures that SSE can only be enabled when:
  # 1. SSE is being disabled (always allowed)
  # 2. Map is being created (skip validation, will be checked on first update)
  # 3. Community Edition mode (always allowed)
  # 4. Enterprise mode with active subscription
  defp validate_sse_subscription(changeset, _context) do
    sse_enabled = Ash.Changeset.get_attribute(changeset, :sse_enabled)
    map_id = changeset.data.id

    cond do
      # Not enabling SSE - no validation needed
      not sse_enabled ->
        :ok

      # Map creation (no ID yet) - skip validation
      is_nil(map_id) ->
        :ok

      true ->
        case sse_enablement_status(map_id) do
          :ok -> :ok
          {:error, message} -> {:error, field: :sse_enabled, message: message}
        end
    end
  end

  def sse_enablement_status(map_id) do
    if WandererApp.Env.map_subscriptions_enabled?() do
      case WandererApp.Map.is_subscription_active?(map_id) do
        {:ok, true} ->
          :ok

        {:ok, false} ->
          {:error, "Active subscription required to enable SSE"}

        {:error, reason} ->
          Logger.error("Error checking subscription status: #{inspect(reason)}")
          {:error, "Unable to verify subscription status"}
      end
    else
      :ok
    end
  end
end

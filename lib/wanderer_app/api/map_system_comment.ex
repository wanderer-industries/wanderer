defmodule WandererApp.Api.MapSystemComment do
  @moduledoc false

  use Ash.Resource,
    domain: WandererApp.Api,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshJsonApi.Resource]

  changes do
    change {WandererApp.Api.Changes.RequireMapAvailable, via: :system},
      on: [:create, :update, :destroy]
  end

  postgres do
    repo(WandererApp.Repo)
    table("map_system_comments_v1")

    references do
      # Deleting a source map removes the records inherited from that map.
      # Inherited copies are worthless once the map they were copied from is
      # gone, so they go with it.
      reference :inherited_from_map, on_delete: :delete
    end
  end

  # /api/v1 exposes comments read-only (get, index, index by_system_id), so
  # only :read is scoped. Create/update/destroy exist for internal
  # callers, which reach them as trusted actors via the bypass.
  policies do
    bypass WandererApp.Api.Policies.MapScoped.trusted() do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if WandererApp.Api.Policies.MapScoped.in_token_map([:system, :map_id])
    end
  end

  json_api do
    type "map_system_comments"

    includes([
      :system,
      :character
    ])

    default_fields([
      :text
    ])

    routes do
      base("/map_system_comments")

      get(:read)
      index :read

      # Custom route for system-specific comments
      index :by_system_id, route: "/by_system/:system_id"
    end
  end

  code_interface do
    define(:create, action: :create)
    define(:destroy, action: :destroy)
    define(:inherited_by_system, action: :inherited_by_system, args: [:system_id, :source_map_id])

    define(:by_id,
      get_by: [:id],
      action: :read
    )

    define(:by_system_id, action: :by_system_id, args: [:system_id])
  end

  actions do
    default_accept [
      :system_id,
      :character_id,
      :text
    ]

    defaults [:read, :destroy]

    create :create do
      primary? true

      accept [
        :system_id,
        :character_id,
        :text,
        :inherited_from_map_id
      ]
    end

    update :update do
      primary? true
      require_atomic? false
      accept [:text]
    end

    read :by_system_id do
      argument(:system_id, :string, allow_nil?: false)

      filter(expr(system_id == ^arg(:system_id)))
    end

    read :inherited_by_system do
      argument(:system_id, :string, allow_nil?: false)
      argument(:source_map_id, :uuid, allow_nil?: false)

      filter(
        expr(system_id == ^arg(:system_id) and inherited_from_map_id == ^arg(:source_map_id))
      )
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :text, :string do
      allow_nil? false
      public? true
    end

    create_timestamp(:inserted_at)
    update_timestamp(:updated_at)
  end

  relationships do
    belongs_to :system, WandererApp.Api.MapSystem do
      attribute_writable? true
      public? true
    end

    belongs_to :character, WandererApp.Api.Character do
      attribute_writable? true
      public? true
    end

    belongs_to :inherited_from_map, WandererApp.Api.Map do
      attribute_writable? true
      public? true
      allow_nil? true
    end
  end
end

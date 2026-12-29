defmodule WandererApp.Api.MapSystemStructure do
  @moduledoc """
  Ash resource representing a structure in a given map system.

  """

  @derive {Jason.Encoder,
           only: [
             :id,
             :system_id,
             :solar_system_id,
             :solar_system_name,
             :structure_type_id,
             :structure_type,
             :character_eve_id,
             :name,
             :notes,
             :owner_name,
             :owner_ticker,
             :owner_id,
             :status,
             :end_time,
             :inherited_from_map_id,
             :inserted_at,
             :updated_at
           ]}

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
    table("map_system_structures_v1")

    references do
      # Deleting a source map removes the records inherited from that map.
      # Inherited copies are worthless once the map they were copied from is
      # gone, so they go with it.
      reference :inherited_from_map, on_delete: :delete
    end
  end

  # Structures expose full CRUD on /api/v1. Read/update/destroy are filter
  # checks (out-of-scope rows are invisible -> 404); create has no existing row
  # to filter, so it is a SimpleCheck that looks up the parent system -> 403.
  policies do
    bypass WandererApp.Api.Policies.MapScoped.trusted() do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if WandererApp.Api.Policies.MapScoped.in_token_map([:system, :map_id])
    end

    policy action_type([:update, :destroy]) do
      authorize_if WandererApp.Api.Policies.MapScoped.parent_in_token_map([:system, :map_id])
    end

    policy action_type(:create) do
      authorize_if WandererApp.Api.Policies.MapScoped.create_parent_in_token_map(
                     WandererApp.Api.MapSystem,
                     :system_id
                   )
    end
  end

  json_api do
    type "map_system_structures"

    includes([
      :system
    ])

    default_fields([
      :structure_type_id,
      :structure_type,
      :character_eve_id,
      :solar_system_name,
      :solar_system_id,
      :name,
      :notes,
      :owner_name,
      :owner_ticker,
      :owner_id,
      :status,
      :end_time
    ])

    # Enable automatic filtering and sorting
    derive_filter?(true)
    derive_sort?(true)

    routes do
      base("/map_system_structures")

      get(:read)
      index :read
      post(:create)
      patch(:update)
      delete(:destroy)

      # Custom routes for specific queries
      index :all_active, route: "/active"
      index :by_system_id, route: "/by_system/:system_id"
    end
  end

  code_interface do
    define(:all_active, action: :all_active)
    define(:create, action: :create)
    define(:update, action: :update)
    define(:inherited_by_system, action: :inherited_by_system, args: [:system_id, :source_map_id])

    define(:by_id,
      get_by: [:id],
      action: :read
    )

    define(:by_system_id,
      action: :by_system_id,
      args: [:system_id]
    )

    define(:destroy, action: :destroy)
  end

  actions do
    default_accept [
      :system_id,
      :solar_system_name,
      :solar_system_id,
      :structure_type_id,
      :structure_type,
      :character_eve_id,
      :name,
      :notes,
      :owner_name,
      :owner_ticker,
      :owner_id,
      :status,
      :end_time
    ]

    defaults [:read, :destroy]

    read :all_active do
      prepare build(sort: [updated_at: :desc])
    end

    read :by_system_id do
      argument :system_id, :string, allow_nil?: false
      filter(expr(system_id == ^arg(:system_id)))
    end

    create :create do
      primary? true

      accept [
        :system_id,
        :solar_system_name,
        :solar_system_id,
        :structure_type_id,
        :structure_type,
        :character_eve_id,
        :name,
        :notes,
        :owner_name,
        :owner_ticker,
        :owner_id,
        :status,
        :end_time,
        :inherited_from_map_id
      ]
    end

    read :inherited_by_system do
      argument(:system_id, :string, allow_nil?: false)
      argument(:source_map_id, :uuid, allow_nil?: false)

      filter(
        expr(system_id == ^arg(:system_id) and inherited_from_map_id == ^arg(:source_map_id))
      )
    end

    update :update do
      primary? true
      require_atomic? false

      accept [
        :system_id,
        :solar_system_name,
        :solar_system_id,
        :structure_type_id,
        :structure_type,
        :character_eve_id,
        :name,
        :notes,
        :owner_name,
        :owner_ticker,
        :owner_id,
        :status,
        :end_time
      ]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :structure_type_id, :string do
      allow_nil? false
      public? true
    end

    attribute :structure_type, :string do
      allow_nil? false
      public? true
    end

    attribute :character_eve_id, :string do
      allow_nil? false
      public? true
    end

    attribute :solar_system_name, :string do
      allow_nil? false
      public? true
    end

    attribute :solar_system_id, :integer do
      allow_nil? false
      public? true
    end

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :notes, :string do
      allow_nil? true
      public? true
    end

    attribute :owner_name, :string do
      allow_nil? true
      public? true
    end

    attribute :owner_ticker, :string do
      allow_nil? true
      public? true
    end

    attribute :owner_id, :string do
      allow_nil? true
      public? true
    end

    attribute :status, :string do
      allow_nil? true
      public? true
    end

    attribute :end_time, :utc_datetime_usec do
      allow_nil? true
      public? true
    end

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  relationships do
    belongs_to :system, WandererApp.Api.MapSystem do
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

defmodule WandererAppWeb.Maps.MapSettings.CommonTab do
  use WandererAppWeb, :html

  attr :form, :any, required: true
  attr :uri, :any, required: true
  attr :characters, :list, required: true
  attr :available_scopes, :list, required: true
  attr :maintenance_enabled?, :boolean, default: false
  attr :maintenance_busy?, :boolean, default: false

  def content(assigns) do
    ~H"""
    <div class="flex h-full min-h-0 flex-col">
      <section class="mb-4 shrink-0 rounded-sm border border-neutral-700/80 bg-neutral-900/30 p-4">
        <div class="flex items-center justify-between gap-6">
          <div class="flex min-w-0 items-start gap-3">
            <.icon name="hero-wrench-solid" class="mt-0.5 size-5 shrink-0 text-sky-400/80" />
            <div class="min-w-0">
              <h2 class="text-sm font-medium text-neutral-200">Maintenance mode</h2>

              <p class="mt-1 text-sm font-normal leading-5 text-neutral-500">
                Pause this map for all users to import data safely.
              </p>
            </div>
          </div>

          <button
            id="map-maintenance-toggle"
            type="button"
            role="switch"
            aria-checked={to_string(@maintenance_enabled?)}
            aria-label={
              if @maintenance_enabled?,
                do: "Disable maintenance mode",
                else: "Enable maintenance mode"
            }
            phx-click="toggle-maintenance"
            phx-value-enabled={to_string(not @maintenance_enabled?)}
            disabled={@maintenance_busy?}
            class="relative h-6 w-[5.75rem] shrink-0 select-none rounded-sm focus-visible:outline focus-visible:outline-1 focus-visible:outline-sky-300 disabled:cursor-wait disabled:opacity-50"
          >
            <span
              class={[
                "absolute inset-0 rounded-sm border transition-colors duration-200",
                if(@maintenance_enabled?,
                  do: "border-sky-400/70 bg-sky-400/20",
                  else: "border-neutral-600 bg-neutral-800"
                )
              ]}
              aria-hidden="true"
            >
              <span class={[
                "absolute top-0.5 size-[18px] rounded-[2px] border transition-[left,background-color,border-color] duration-200",
                if(@maintenance_enabled?,
                  do: "right-0.5 border-sky-300/80 bg-sky-300",
                  else: "left-0.5 border-neutral-500 bg-neutral-500"
                )
              ]} />
              <span class={[
                "absolute inset-y-0 flex items-center text-[10px] font-medium uppercase tracking-wide",
                if(@maintenance_enabled?,
                  do: "left-2 right-7 justify-start text-sky-200",
                  else: "left-7 right-2 justify-end text-neutral-400"
                )
              ]}>
                {if @maintenance_enabled?, do: "Enabled", else: "Disabled"}
              </span>
            </span>
          </button>
        </div>

        <p :if={@maintenance_busy?} role="status" class="mt-2 text-xs font-normal text-neutral-400">
          A maintenance operation is running. Please wait before changing this mode.
        </p>
      </section>

      <.form
        :let={form}
        id="map-settings-common-form"
        for={@form}
        phx-change="validate"
        phx-submit="edit"
        autocomplete="off"
        class="mapSettingsCommonForm !h-auto flex-1"
      >
        <fieldset
          disabled={@maintenance_enabled?}
          class="mapSettingsCommonContent custom-scrollbar [&>label.form-control>.inputContainer]:mb-1"
        >
          <div class="grid grid-cols-2 items-start gap-4 [&_.label-text-alt>span]:hidden [&_.label-text-alt]:before:mr-1 [&_.label-text-alt]:before:content-['*'] [&>label.form-control>.inputContainer]:mb-0.5 [&>label.form-control>.label]:h-6 [&>label.form-control>.label]:py-0.5">
            <.input type="text" field={form[:name]} label="Map Name" placeholder="Map Name" />
            <.input
              type="text"
              field={form[:slug]}
              label="Map Slug"
              prefix={@uri}
              placeholder="map-slug"
            />
          </div>

          <.input
            type="textarea"
            field={form[:description]}
            label="Public description"
            placeholder="Public description"
          />
          <WandererAppWeb.Maps.MapSettings.SettingsSelect.select
            field={form[:owner_id]}
            wrapper_class="mt-2"
            label="Map owner"
            options={Enum.map(@characters, fn character -> {character.label, character.id} end)}
          />
          <div class="mt-4 flex items-center gap-3">
            <span class="shrink-0 text-xs font-normal uppercase tracking-wide text-stone-500">
              Automatically tracked space types
            </span>
            <div class="h-px flex-1 border-t border-stone-700" />
          </div>

          <div class="mt-1 grid grid-cols-1 gap-x-8 sm:grid-cols-2">
            <.input
              :for={scope_option <- @available_scopes}
              type="checkbox"
              id={"form_scopes_#{scope_option.value}"}
              name={"form[scopes][#{scope_option.value}]"}
              label={scope_option.label}
              value={scope_option.value in current_scopes(form)}
            />
          </div>

          <div class="mt-4 flex items-center gap-3">
            <span class="shrink-0 text-xs font-normal uppercase tracking-wide text-stone-500">
              Access restrictions
            </span>
            <div class="h-px flex-1 border-t border-stone-700" />
          </div>

          <.input
            type="checkbox"
            field={form[:only_tracked_characters]}
            label="Allow only tracked characters"
          />
        </fieldset>
      </.form>
    </div>
    """
  end

  defp current_scopes(form) do
    form
    |> Phoenix.HTML.Form.input_value(:scopes)
    |> Kernel.||([])
    |> Enum.map(fn
      scope when is_atom(scope) -> Atom.to_string(scope)
      scope when is_binary(scope) -> scope
    end)
  end
end

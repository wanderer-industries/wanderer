defmodule WandererAppWeb.Maps.MapSettings.SettingsSeparator do
  use WandererAppWeb, :html

  attr :label, :string, required: true

  def separator(assigns) do
    ~H"""
    <div role="separator" aria-label={@label} class="flex min-w-0 items-center gap-3">
      <span class="shrink-0 text-xs font-medium uppercase tracking-wider text-stone-300">
        {@label}
      </span>
      <span class="min-w-0 flex-1 border-t-2 border-dotted border-neutral-700" />
    </div>
    """
  end
end

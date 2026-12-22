defmodule NervesDesktopWeb.UI do
  use Phoenix.Component
  import NervesDesktopWeb.CoreComponents

  @doc """
  Renders a page header: title, one-line summary, and an actions slot.

  The page is already named in the sidebar, so the header stays quiet and
  gives its weight to the actions instead.
  """
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="flex flex-col gap-3 border-b border-rule pb-4 lg:flex-row lg:items-center lg:justify-between lg:gap-6">
      <div class="min-w-0">
        <h1 class="font-display text-[1.625rem] leading-tight font-semibold">{@title}</h1>
        <p :if={@subtitle} class="mt-0.5 text-[13px] text-muted">{@subtitle}</p>
      </div>
      <div :if={@actions != []} class="shrink-0">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc """
  Renders a panel: the app's one container.

  The `label` sits on the rule that bounds the panel. Pass `step` when the
  panels form a real sequence, and `done` once that step is satisfied. Pass
  `bleed` to run the panel to the edges of the page, past its padding.
  """
  attr :label, :string, default: nil
  attr :step, :integer, default: nil
  attr :done, :boolean, default: false
  attr :bleed, :boolean, default: false
  attr :class, :any, default: nil
  attr :body_class, :any, default: "p-4"
  attr :rest, :global
  slot :actions
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <section
      class={[
        "nd-panel flex flex-col",
        @bleed && "-mx-6 shrink-0 rounded-none border-x-0 lg:-mx-8",
        @class
      ]}
      {@rest}
    >
      <div
        :if={@label || @step}
        class={[
          "flex items-center gap-2.5 border-b border-rule bg-sunk py-2.5",
          if(@bleed, do: "px-6 lg:px-8", else: "rounded-t-[9px] px-4")
        ]}
      >
        <span
          :if={@step}
          class={[
            "flex size-5 shrink-0 items-center justify-center rounded-full font-mono text-2xs font-semibold text-white transition-colors",
            (@done && "bg-live") || "bg-primary"
          ]}
        >
          <.icon :if={@done} name="hero-check" class="size-3" />
          <span :if={!@done}>{@step}</span>
        </span>
        <span class="nd-legend min-w-0 flex-1">
          <span class="truncate">{@label}</span>
        </span>
        <div :if={@actions != []} class="flex shrink-0 items-center gap-1">
          {render_slot(@actions)}
        </div>
      </div>
      <div class={["min-h-0 flex-1", @body_class]}>{render_slot(@inner_block)}</div>
    </section>
    """
  end

  @doc """
  Renders the discovery readout: whether scanning is live, when it last ran,
  and a control to run it again.
  """
  attr :last_scan_at, :any, required: true
  attr :id, :string, default: "scanning-status"
  attr :on_refresh, :string, default: nil
  attr :class, :string, default: nil

  def scanning_status(assigns) do
    ~H"""
    <div class={["flex items-center gap-3", @class]}>
      <span class="nd-chip nd-chip-live">
        <span class="nd-led motion-safe:animate-pulse"></span> Scanning
      </span>

      <p class="text-xs text-muted">
        Last scan
        <time
          id={@id}
          datetime={DateTime.to_iso8601(@last_scan_at)}
          phx-hook="LocalTime"
          class="font-mono tabular-nums text-ink"
        >
          {Calendar.strftime(@last_scan_at, "%H:%M:%S")}
        </time>
      </p>

      <button
        :if={@on_refresh}
        phx-click={@on_refresh}
        phx-throttle="2000"
        class="nd-btn nd-btn-secondary"
      >
        <.icon name="hero-arrow-path" class="size-4" /> Scan now
      </button>
    </div>
    """
  end

  @doc """
  Renders the console connection bar: pick a device, optionally supply a
  password, and open or close the session.
  """
  attr :devices, :list, required: true
  attr :selected_target, :string, required: true
  attr :password, :string, required: true
  attr :status, :atom, required: true, values: [:connected, :disconnected]
  attr :on_change, :string, default: "validate_connection"
  attr :on_submit, :string, default: "connect"
  attr :on_disconnect, :string, default: "disconnect"

  def ssh_connection_form(assigns) do
    ~H"""
    <.form
      :let={f}
      for={to_form(%{"target" => @selected_target, "password" => @password}, as: :connection)}
      id="connection-form"
      phx-change={@on_change}
      phx-submit={@on_submit}
      class="flex flex-wrap items-end gap-3"
    >
      <div class="w-56">
        <.input
          field={f[:target]}
          type="select"
          label="Device"
          disabled={@status != :disconnected}
          options={device_options(@devices)}
        />
      </div>

      <div class="w-40">
        <.input
          field={f[:password]}
          type="password"
          label="Password"
          disabled={@status != :disconnected}
          placeholder="Leave blank for keys"
          autocomplete="off"
        />
      </div>

      <%= if @status == :disconnected do %>
        <button type="submit" class="nd-btn nd-btn-primary">
          <.icon name="hero-bolt" class="size-4" /> Connect
        </button>
      <% else %>
        <button type="button" phx-click={@on_disconnect} class="nd-btn nd-btn-secondary">
          <.icon name="hero-x-mark" class="size-4" /> Disconnect
        </button>
      <% end %>
    </.form>
    """
  end

  defp device_options(devices) do
    {other, known} = Enum.split_with(devices, &NervesDesktop.Device.unknown?/1)
    known_options = [{"Select a device", ""} | Enum.map(known, &device_option/1)]

    case other do
      [] -> known_options
      other -> known_options ++ [{"Other hosts", Enum.map(other, &device_option/1)}]
    end
  end

  defp device_option(device), do: {device[:name] || device[:hostname], device[:target]}

  @doc """
  Renders an empty or waiting state inside a panel.
  """
  attr :icon, :string, default: nil
  attr :class, :string, default: nil
  slot :inner_block, required: true

  def placeholder(assigns) do
    ~H"""
    <div class={[
      "flex items-center justify-center gap-2 rounded-md border border-dashed border-rule-strong bg-sunk px-4 py-6 text-center text-[13px] text-muted",
      @class
    ]}>
      <.icon :if={@icon} name={@icon} class="size-4 shrink-0 text-faint" />
      <div>{render_slot(@inner_block)}</div>
    </div>
    """
  end

  @doc """
  Renders a sidebar navigation link.
  """
  attr :href, :string, required: true
  attr :icon, :string, required: true
  attr :active, :boolean, default: false
  slot :inner_block, required: true

  def nav_link(assigns) do
    ~H"""
    <.link
      href={@href}
      aria-current={@active && "page"}
      class={["nd-nav-link", @active && "nd-nav-link-active"]}
    >
      <.icon name={@icon} class="nd-nav-icon size-4 shrink-0 transition-colors" />
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Renders a dropdown menu.

  Open state lives on the server so a re-render cannot close the menu under the
  cursor; the hook only positions the panel once it exists.
  """
  attr :id, :string, required: true
  attr :open, :boolean, default: false
  attr :label, :string, default: "Actions"
  attr :on_toggle, :string, default: "toggle_menu"
  attr :on_close, :string, default: "close_menu"
  slot :inner_block, required: true

  def menu(assigns) do
    ~H"""
    <div class="inline-flex">
      <button
        type="button"
        id={"#{@id}-trigger"}
        phx-click={@on_toggle}
        phx-value-id={@id}
        aria-haspopup="menu"
        aria-expanded={to_string(@open)}
        aria-label={@label}
        class="nd-btn nd-btn-secondary w-9 px-0"
      >
        <.icon name="hero-ellipsis-vertical" class="size-4" />
      </button>

      <div
        :if={@open}
        id={"#{@id}-panel"}
        phx-hook="MenuPanel"
        data-trigger={"#{@id}-trigger"}
        phx-click-away={@on_close}
        phx-window-keydown={@on_close}
        phx-key="escape"
        role="menu"
        class="nd-menu"
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  Renders an inline code reference inside prose.

  Takes its text as an attribute rather than a slot so template formatting can
  never wrap the tag and leave whitespace inside the tinted box.
  """
  attr :text, :string, required: true

  def code(assigns) do
    ~H"""
    <code class="nd-code-inline">{@text}</code>
    """
  end

  @doc """
  Renders a value that copies to the clipboard when clicked.
  """
  attr :value, :string, default: nil
  attr :class, :string, default: nil
  attr :fallback, :string, default: "unknown"

  def copyable(assigns) do
    ~H"""
    <button
      :if={@value}
      type="button"
      phx-click={Phoenix.LiveView.JS.dispatch("phx:copy", detail: %{text: @value})}
      title={"Copy #{@value}"}
      class={["nd-copy group/copy", @class]}
    >
      <span class="truncate">{@value}</span>
      <.icon
        name="hero-clipboard"
        class="size-3 shrink-0 opacity-0 transition-opacity group-hover/copy:opacity-100"
      />
    </button>
    <span :if={!@value} class={["font-mono text-xs text-faint", @class]}>{@fallback}</span>
    """
  end
end

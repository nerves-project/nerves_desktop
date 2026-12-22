defmodule NervesDesktop.MCP do
  @moduledoc """
  Runs the app's MCP server and keeps its devices those of the device list.

  There is one server for every device. It is off until it is started, and
  whether it is on is written to disk along with its port, so quitting and
  reopening the app brings it back where an MCP client expects it.

  A device is known to the server by its target: its hostname, address or
  serial port. Every Nerves, serial and static device in the list is offered
  with its link closed. A link is opened by connecting the device here, or by
  an agent with the server's `connect_device` tool, and the connected devices
  are written to disk too. A connected device stays with the server while it
  is away, so an agent can wait for it to come back from a reboot.

  Agents cannot add or remove devices. That is done in the device list.

  Everything a connected device prints, including what an agent causes, is
  appended to a file in the system's temporary directory. It stays there until
  the system clears it out, so a session can be read back later or followed
  with `tail -f` while an agent is at work.
  """

  use GenServer

  require Logger

  alias NervesDesktop.Device
  alias NervesDesktop.DeviceScanner
  alias NervesDesktop.Firmware.Catalog

  @topic "mcp"
  @ports 13_000..13_099
  @log_limit 5_000_000
  @client_name "nerves-desktop"

  @type server :: %{port: :inet.port_number(), url: binary()}
  @type link :: %{port: :inet.port_number(), url: binary(), log: binary() | nil}

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  The PubSub topic that receives `{:mcp_changed, links}`.
  """
  def topic, do: @topic

  @doc """
  Starts the MCP server, on the port it had before if that is free.
  """
  @spec start(GenServer.server()) :: {:ok, server()} | {:error, term()}
  def start(mcp \\ __MODULE__), do: GenServer.call(mcp, :start, 15_000)

  @doc """
  Stops the MCP server. Its port and connected devices are kept for next time.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(mcp \\ __MODULE__), do: GenServer.call(mcp, :stop, 15_000)

  @doc """
  The running server, or nil while it is off.
  """
  @spec server(GenServer.server()) :: server() | nil
  def server(mcp \\ __MODULE__), do: GenServer.call(mcp, :server)

  @doc """
  Opens the server's link to a device, starting the server if it is off.
  """
  @spec connect(GenServer.server(), map()) :: {:ok, link()} | {:error, term()}
  def connect(mcp \\ __MODULE__, device), do: GenServer.call(mcp, {:connect, device}, 45_000)

  @doc """
  Closes the server's link to a device.
  """
  @spec disconnect(GenServer.server(), binary()) :: :ok
  def disconnect(mcp \\ __MODULE__, target),
    do: GenServer.call(mcp, {:disconnect, target}, 45_000)

  @doc """
  The devices the running server is connected to, keyed by device target.
  """
  @spec links(GenServer.server()) :: %{binary() => link()}
  def links(mcp \\ __MODULE__), do: GenServer.call(mcp, :links)

  @doc """
  The targets of the devices that answer over their link.

  An open link is not enough, as an SSH link counts as open before the login.
  Every device is asked in turn, so call this where waiting does no harm.
  """
  @spec up(term()) :: MapSet.t(binary())
  def up(server_id \\ server_id()) do
    case NervesMCP.devices(server_id) do
      {:ok, devices} ->
        for %{id: target, link: :connected, mode: mode} <- devices,
            mode in [:nerves, :elixir, :shell],
            into: MapSet.new(),
            do: target

      {:error, _not_running} ->
        MapSet.new()
    end
  end

  @doc """
  Makes the devices the server offers those of the device list.
  """
  @spec sync(GenServer.server(), [map()]) :: :ok
  def sync(mcp \\ __MODULE__, devices), do: GenServer.call(mcp, {:sync, devices}, 45_000)

  @doc """
  The id of the app's server in `NervesMCP`.
  """
  def server_id do
    Application.get_env(:nerves_desktop, __MODULE__, []) |> Keyword.get(:server_id, __MODULE__)
  end

  @doc """
  The name the server goes by in an MCP client.
  """
  def client_name, do: @client_name

  @doc """
  The shell command that adds the server to an agent.
  """
  @spec add_command(:claude_code | :codex, binary()) :: binary()
  def add_command(:claude_code, url), do: "claude mcp add --transport http #{@client_name} #{url}"
  def add_command(:codex, url), do: "codex mcp add #{@client_name} --url #{url}"

  @doc """
  The PubSub topic that receives `{:mcp_log, target}` each time something was
  added to a device's log.
  """
  def log_topic(target), do: "mcp_log:#{target}"

  @doc false
  def record(target, log, data) do
    File.write!(log, data, [:append])
    Phoenix.PubSub.broadcast(NervesDesktop.PubSub, log_topic(target), {:mcp_log, target})
  end

  @doc """
  The file holding what a device printed while connected, if there is one yet.
  """
  @spec log_path(binary(), binary() | nil) :: binary() | nil
  def log_path(target, dir \\ log_dir()) do
    path = log_file(target, dir)
    if path && File.exists?(path), do: path
  end

  defp log_dir do
    Application.get_env(:nerves_desktop, __MODULE__, [])
    |> Keyword.get(:log_dir, default_log_dir())
  end

  defp default_log_dir, do: Path.join([System.tmp_dir!(), "nerves_desktop", "mcp"])

  defp log_file(_target, nil), do: nil
  defp log_file(target, dir), do: Path.join(dir, log_name(target) <> ".log")

  defp log_name(target) do
    target
    |> Path.basename()
    |> String.replace_suffix(".local", "")
    |> String.replace(~r/[^A-Za-z0-9_-]+/, "-")
    |> String.trim("-")
  end

  @doc """
  Where the server's state is kept unless configured otherwise.
  """
  def default_path do
    Path.join(:filename.basedir(:user_data, ~c"NervesDesktop"), "mcp.json")
  end

  @impl true
  def init(opts) do
    path = Keyword.get(opts, :path, default_path())
    follow? = Keyword.get(opts, :follow, true)
    if follow?, do: Phoenix.PubSub.subscribe(NervesDesktop.PubSub, "discovery")

    state =
      Map.merge(load(path), %{
        path: path,
        follow?: follow?,
        range: Keyword.get(opts, :ports, @ports),
        log_dir: Keyword.get(opts, :log_dir, default_log_dir()),
        server_id: Keyword.get(opts, :server_id, __MODULE__),
        listed: %{}
      })

    {:ok, state, {:continue, :restore}}
  end

  @impl true
  def handle_continue(:restore, state) do
    state = if state.follow?, do: list(state, DeviceScanner.get_devices()), else: state

    if state.on? do
      case bring_up(state) do
        {:ok, restored} ->
          {:noreply, commit(state, restored)}

        {:error, reason} ->
          Logger.warning("Could not restore the MCP server: #{inspect(reason)}")
          {:noreply, state}
      end
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_call(:start, _from, state) do
    case bring_up(%{state | on?: true}) do
      {:ok, started} -> {:reply, {:ok, running(started)}, commit(state, started, :broadcast)}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call(:stop, _from, state) do
    stopped = %{follow_agents(state) | on?: false}
    NervesMCP.stop_server(state.server_id)

    {:reply, :ok, commit(state, stopped, :broadcast)}
  end

  @impl true
  def handle_call(:server, _from, state), do: {:reply, running(state), state}

  @impl true
  def handle_call({:connect, device}, _from, state) do
    entry = entry(device)
    followed = follow_agents(state)
    wanted = %{followed | on?: true, connected: Map.put(followed.connected, entry.target, entry)}

    with {:ok, _config} <- usable(entry),
         :ok <- start_log(followed, entry),
         {:ok, connected} <- bring_up(wanted) do
      {:reply, {:ok, linked(connected)[entry.target]}, commit(state, connected, :broadcast)}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:disconnect, target}, _from, state) do
    wanted = follow_agents(state)
    wanted = %{wanted | connected: Map.delete(wanted.connected, target)}

    {:reply, :ok, commit(state, offer(wanted), :broadcast)}
  end

  @impl true
  def handle_call(:links, _from, state), do: {:reply, linked(state), state}

  @impl true
  def handle_call({:sync, devices}, _from, state), do: {:reply, :ok, synced(state, devices)}

  @impl true
  def handle_info({:devices_updated, devices}, state), do: {:noreply, synced(state, devices)}

  defp synced(state, devices) do
    commit(state, state |> follow_agents() |> list(devices) |> offer())
  end

  # Unknown hosts are left out unless they were connected by hand.
  defp list(state, devices) do
    listed =
      devices
      |> Enum.reject(&Device.unknown?/1)
      |> Map.new(&{&1[:target], entry(&1)})

    %{state | listed: listed}
  end

  defp running(state) do
    with %{port: port, url: url} <- NervesMCP.server(state.server_id), do: %{port: port, url: url}
  end

  defp linked(state) do
    case running(state) do
      nil ->
        %{}

      server ->
        Map.new(state.connected, fn {target, _entry} ->
          {target, Map.put(server, :log, log_file(target, state.log_dir))}
        end)
    end
  end

  defp bring_up(state) do
    case running(state) do
      nil -> launch(state)
      _server -> {:ok, offer(state)}
    end
  end

  defp launch(state) do
    if state.log_dir, do: File.mkdir_p(state.log_dir)
    Enum.each(Map.values(state.connected), &prepare(state, &1))

    opts =
      [
        config: %{"devices" => devices(state)},
        port: Enum.uniq(List.wrap(state.port) ++ Enum.to_list(state.range)),
        ip: :loopback,
        config_tools: false
      ] ++ output(state.log_dir)

    case NervesMCP.start_server(state.server_id, opts) do
      {:ok, server} -> {:ok, %{state | port: server.port}}
      {:error, :already_started} -> {:ok, offer(state)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp output(nil), do: []
  defp output(dir), do: [on_output: &record(&1, log_file(&1, dir), &2)]

  # Loads the devices into the running server, which keeps the links of those
  # that did not change.
  defp offer(state) do
    wanted = devices(state)

    with %{} <- running(state),
         {:ok, %{"devices" => current}} when current != wanted <-
           NervesMCP.config(state.server_id),
         {:error, message} <- NervesMCP.load_config(state.server_id, %{"devices" => wanted}) do
      Logger.warning("Could not update the MCP server's devices: #{message}")
    end

    state
  end

  # An agent can connect and disconnect devices too, and the server's config is
  # where that shows.
  defp follow_agents(state) do
    with %{} <- running(state),
         {:ok, %{"devices" => devices}} <- NervesMCP.config(state.server_id) do
      connected =
        for {target, %{"connect" => true} = device} <- devices, into: %{} do
          {target, state.connected[target] || state.listed[target] || entry(target, device)}
        end

      %{state | connected: connected}
    else
      _not_running -> state
    end
  end

  defp devices(state) do
    for {target, entry} <- Map.merge(state.listed, state.connected),
        {:ok, device} <- [usable(entry, is_map_key(state.connected, target))],
        into: %{} do
      {target, device}
    end
  end

  # A device the server would refuse is left out, or it would refuse them all.
  defp usable(entry, connect? \\ true) do
    with {:ok, target} <- NervesMCP.Config.normalize_id(entry.target) do
      NervesMCP.Config.normalize_device(target, Map.put(device(entry), "connect", connect?))
    end
  end

  defp device(%{type: :uart, target: target}), do: %{"type" => "uart", "port" => target}

  defp device(%{target: target} = entry) do
    Map.merge(%{"type" => "ssh", "host" => target, "user" => "root"}, password(entry))
  end

  # nerves_mcp hands passwords to sshpass, so without it only key logins work.
  defp password(entry) do
    case Catalog.password_for(entry) do
      password when is_binary(password) ->
        if System.find_executable("sshpass"), do: %{"pass" => password}, else: %{}

      nil ->
        %{}
    end
  end

  defp entry(device) do
    %{
      target: device[:target],
      type: if(device[:type] == :uart, do: :uart, else: :network),
      product: device[:product]
    }
  end

  defp entry(target, %{"type" => type}) do
    %{target: target, type: if(type == "uart", do: :uart, else: :network), product: nil}
  end

  # Starting the server prepares the logs of every connected device.
  defp start_log(state, entry) do
    if running(state) && not is_map_key(state.connected, entry.target), do: prepare(state, entry)
    :ok
  end

  defp prepare(%{log_dir: nil}, _entry), do: :ok

  defp prepare(state, entry) do
    log = log_file(entry.target, state.log_dir)
    with {:ok, %{size: size}} when size > @log_limit <- File.stat(log), do: File.rm(log)

    with :ok <- File.mkdir_p(Path.dirname(log)), :ok <- File.write(log, "", [:append]) do
      :ok
    else
      {:error, reason} -> Logger.warning("Could not prepare MCP log #{log}: #{inspect(reason)}")
    end
  end

  defp commit(old, new, broadcast \\ nil) do
    if saved(old) != saved(new), do: save(new)

    if broadcast || linked(old) != linked(new) do
      Phoenix.PubSub.broadcast(NervesDesktop.PubSub, @topic, {:mcp_changed, linked(new)})
    end

    new
  end

  defp saved(state), do: Map.take(state, [:on?, :port, :connected])

  defp load(nil), do: %{on?: false, port: nil, connected: %{}}

  # Before there was one server, the file had a port per device and no "on".
  defp load(path) do
    with {:ok, json} <- File.read(path),
         {:ok, %{"enabled" => enabled} = saved} when is_list(enabled) <- Jason.decode(json) do
      %{
        on?: Map.get(saved, "on", enabled != []) == true,
        port: if(is_integer(saved["port"]), do: saved["port"]),
        connected: Map.new(enabled, &{&1["target"], decode_entry(&1)})
      }
    else
      _ -> load(nil)
    end
  end

  defp decode_entry(entry) do
    %{
      target: entry["target"],
      type: if(entry["type"] == "uart", do: :uart, else: :network),
      product: entry["product"]
    }
  end

  defp save(%{path: nil}), do: :ok

  defp save(state) do
    json =
      Jason.encode!(
        %{on: state.on?, port: state.port, enabled: Map.values(state.connected)},
        pretty: true
      )

    tmp = state.path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(state.path)),
         :ok <- File.write(tmp, json),
         :ok <- File.rename(tmp, state.path) do
      :ok
    else
      {:error, reason} ->
        Logger.warning(
          "Could not save the MCP server's state to #{state.path}: #{inspect(reason)}"
        )
    end
  end
end

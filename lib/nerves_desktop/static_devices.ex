defmodule NervesDesktop.StaticDevices do
  @moduledoc """
  Remembers the devices that were added by hand.

  Discovery only finds what answers mDNS on the local network, so a device on
  another subnet or behind a VPN never shows up on its own. One added here by
  hostname or IP address is always listed, and is written to disk so it is
  still there the next time the app opens.
  """

  use GenServer

  require Logger

  @label "[a-z0-9]([a-z0-9_-]*[a-z0-9])?"
  @hostname Regex.compile!("^#{@label}(\\.#{@label})*$")

  @type entry :: %{host: binary(), name: binary() | nil, added_at: DateTime.t() | nil}

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Adds a device by hostname or IP address. The name to show for it may be nil.
  """
  @spec add(GenServer.server(), binary(), binary() | nil) :: {:ok, entry()} | {:error, atom()}
  def add(server \\ __MODULE__, host, name) do
    with {:ok, entry} <- entry(host, name), do: GenServer.call(server, {:add, entry})
  end

  @spec remove(GenServer.server(), binary()) :: :ok
  def remove(server \\ __MODULE__, host), do: GenServer.call(server, {:remove, host})

  @doc """
  The added devices, oldest first.
  """
  @spec list(GenServer.server()) :: [entry()]
  def list(server \\ __MODULE__), do: GenServer.call(server, :list)

  @doc """
  Puts the added devices first, in the order they were added, whether or not
  discovery found them. The other discovered devices keep their order.
  """
  @spec merge([map()], [entry()]) :: [map()]
  def merge(devices, entries) do
    {devices, missing} =
      Enum.reduce(entries, {devices, []}, fn entry, {devices, missing} ->
        case Enum.find_index(devices, &same_host?(&1, entry.host)) do
          nil -> {devices, [device(entry) | missing]}
          index -> {List.update_at(devices, index, &mark(&1, entry)), missing}
        end
      end)

    {added, others} = Enum.split_with(missing ++ devices, & &1[:static_host])
    hosts = Enum.map(entries, & &1.host)

    Enum.sort_by(added, &Enum.find_index(hosts, fn host -> host == &1.static_host end)) ++ others
  end

  @doc """
  Where the added devices are kept unless configured otherwise.
  """
  def default_path do
    Path.join(:filename.basedir(:user_data, ~c"NervesDesktop"), "devices.json")
  end

  @doc """
  Explains why a device could not be added.
  """
  @spec describe_error(atom()) :: binary()
  def describe_error(:blank), do: "Enter a hostname or IP address."
  def describe_error(:invalid), do: "That is not a hostname or IP address."
  def describe_error(:already_added), do: "That device is already in the list."

  @impl true
  def init(opts) do
    path = Keyword.get(opts, :path, default_path())
    {:ok, %{path: path, entries: load(path)}}
  end

  @impl true
  def handle_call({:add, entry}, _from, state) do
    if Enum.any?(state.entries, &(&1.host == entry.host)) do
      {:reply, {:error, :already_added}, state}
    else
      entry = %{entry | added_at: DateTime.utc_now(:second)}
      state = %{state | entries: state.entries ++ [entry]}
      save(state)
      {:reply, {:ok, entry}, state}
    end
  end

  @impl true
  def handle_call({:remove, host}, _from, state) do
    state = %{state | entries: Enum.reject(state.entries, &(&1.host == normalize(host)))}
    save(state)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call(:list, _from, state), do: {:reply, state.entries, state}

  # The host ends up on an ssh command line, so it may not look like an option.
  defp entry(host, name) when is_binary(host) do
    host = normalize(host)
    name = if is_binary(name), do: String.trim(name), else: ""

    cond do
      host == "" -> {:error, :blank}
      not valid_host?(host) -> {:error, :invalid}
      true -> {:ok, %{host: host, name: if(name != "", do: name), added_at: nil}}
    end
  end

  defp entry(_host, _name), do: {:error, :invalid}

  defp normalize(host), do: host |> String.trim() |> String.downcase()

  defp valid_host?(host) do
    byte_size(host) <= 253 and
      (ip?(host) or Regex.match?(@hostname, host))
  end

  defp ip?(host), do: match?({:ok, _address}, :inet.parse_address(to_charlist(host)))

  defp same_host?(%{type: :network} = device, host) do
    [device[:target], device[:hostname], device[:ip]]
    |> Enum.any?(&(is_binary(&1) and String.downcase(&1) == host))
  end

  defp same_host?(_device, _host), do: false

  defp mark(device, entry) do
    device
    |> Map.put(:static_host, entry.host)
    |> Map.put(:added_at, entry[:added_at])
    |> Map.put(:name, entry.name || device[:name])
  end

  defp device(entry) do
    %{
      id: "network:#{entry.host}",
      name: entry.name || entry.host,
      hostname: entry.host,
      target: entry.host,
      ip: if(ip?(entry.host), do: entry.host),
      type: :network,
      nerves?: false,
      product: nil,
      version: nil,
      platform: nil,
      static_host: entry.host,
      added_at: entry[:added_at]
    }
  end

  defp load(nil), do: []

  defp load(path) do
    with {:ok, json} <- File.read(path),
         {:ok, %{"devices" => devices}} when is_list(devices) <- Jason.decode(json) do
      devices
      |> Enum.flat_map(fn device ->
        case entry(device["host"], device["name"]) do
          {:ok, entry} -> [%{entry | added_at: parse_time(device["added_at"])}]
          {:error, _reason} -> []
        end
      end)
      |> Enum.uniq_by(& &1.host)
    else
      _ -> []
    end
  end

  defp parse_time(time) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, time, _offset} -> time
      {:error, _reason} -> nil
    end
  end

  defp parse_time(_time), do: nil

  defp save(%{path: nil}), do: :ok

  defp save(state) do
    json = Jason.encode!(%{devices: state.entries}, pretty: true)
    tmp = state.path <> ".tmp"

    with :ok <- File.mkdir_p(Path.dirname(state.path)),
         :ok <- File.write(tmp, json),
         :ok <- File.rename(tmp, state.path) do
      :ok
    else
      {:error, reason} ->
        Logger.warning("Could not save devices to #{state.path}: #{inspect(reason)}")
    end
  end
end

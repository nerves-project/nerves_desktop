defmodule NervesDesktop.MCPTest do
  use ExUnit.Case, async: false

  alias NervesDesktop.FakeTransport
  alias NervesDesktop.MCP
  alias NervesMCP.DeviceProbe

  @moduletag :tmp_dir
  @moduletag capture_log: true

  @ports 23_700..23_709
  @server :mcp_under_test

  # Serial ports that do not exist: the link is tried and just keeps retrying.
  defp device(name), do: %{type: :uart, target: "/dev/nerves-desktop-mcp-#{name}"}

  defp board(name, more \\ %{}) do
    Map.merge(%{type: :network, target: "#{name}.local", nerves?: true}, more)
  end

  defp start_mcp(tmp_dir) do
    start_supervised!(
      {MCP,
       name: @server,
       server_id: @server,
       follow: false,
       path: Path.join(tmp_dir, "mcp.json"),
       ports: @ports,
       log_dir: Path.join(tmp_dir, "logs")}
    )
  end

  # Quitting the app takes the server down with it.
  defp quit_app do
    stop_supervised!(MCP)
    NervesMCP.stop_server(@server)
  end

  defp offered do
    {:ok, %{"devices" => devices}} = NervesMCP.config(@server)
    devices
  end

  setup %{tmp_dir: tmp_dir} do
    on_exit(fn -> NervesMCP.stop_server(@server) end)
    {:ok, mcp: start_mcp(tmp_dir)}
  end

  test "is off until it is started", %{mcp: mcp} do
    assert MCP.server(mcp) == nil
    assert MCP.links(mcp) == %{}

    assert {:ok, %{port: 23_700, url: "http://localhost:23700/mcp"} = server} = MCP.start(mcp)
    assert MCP.server(mcp) == server
    assert MCP.start(mcp) == {:ok, server}

    assert MCP.stop(mcp) == :ok
    assert MCP.server(mcp) == nil
    assert NervesMCP.server(@server) == nil
  end

  test "offers the devices of the list by their target, with their links closed", %{mcp: mcp} do
    {:ok, _server} = MCP.start(mcp)
    MCP.sync(mcp, [device("a"), board("nerves-1234")])

    assert %{
             "/dev/nerves-desktop-mcp-a" => %{"type" => "uart", "connect" => false},
             "nerves-1234.local" => %{
               "type" => "ssh",
               "host" => "nerves-1234.local",
               "user" => "root",
               "connect" => false
             }
           } = offered()

    assert MCP.links(mcp) == %{}
  end

  test "offers the devices that were listed before it was started", %{mcp: mcp} do
    MCP.sync(mcp, [board("nerves-1234")])
    {:ok, _server} = MCP.start(mcp)

    assert Map.keys(offered()) == ["nerves-1234.local"]
  end

  test "follows the device list as it changes", %{mcp: mcp} do
    {:ok, _server} = MCP.start(mcp)

    send(mcp, {:devices_updated, [board("one"), board("two")]})
    MCP.sync(mcp, [board("two"), board("three")])

    assert Map.keys(offered()) == ["three.local", "two.local"]
  end

  test "offers static devices and leaves out unknown hosts", %{mcp: mcp} do
    {:ok, _server} = MCP.start(mcp)

    MCP.sync(mcp, [
      board("printer", %{nerves?: false}),
      board("bench", %{nerves?: false, static_host: "bench.local"})
    ])

    assert Map.keys(offered()) == ["bench.local"]
  end

  test "leaves out a device the server could not reach by that name", %{mcp: mcp} do
    {:ok, _server} = MCP.start(mcp)
    MCP.sync(mcp, [board("fine"), %{type: :network, target: "-oProxyCommand=x", nerves?: true}])

    assert Map.keys(offered()) == ["fine.local"]
    assert {:error, _message} = MCP.connect(mcp, %{type: :network, target: "-oProxyCommand=x"})
  end

  test "agents cannot change which devices there are", %{mcp: mcp} do
    {:ok, _server} = MCP.start(mcp)

    assert {:ok, _pid, %{config_tools: false}} = NervesMCP.Instance.lookup(@server, :instance)
  end

  test "connecting a device opens its link and starts the server if it is off", %{mcp: mcp} do
    target = device("a").target

    assert {:ok, %{port: 23_700, url: "http://localhost:23700/mcp"} = link} =
             MCP.connect(mcp, device("a"))

    assert MCP.links(mcp) == %{target => link}
    assert %{^target => %{"connect" => true}} = offered()
    assert MCP.connect(mcp, device("a")) == {:ok, link}

    assert MCP.disconnect(mcp, target) == :ok
    assert MCP.links(mcp) == %{}
    assert MCP.server(mcp) != nil
  end

  test "a listed device that is disconnected stays on offer", %{mcp: mcp} do
    target = device("a").target
    MCP.sync(mcp, [device("a")])
    {:ok, _link} = MCP.connect(mcp, device("a"))

    MCP.disconnect(mcp, target)

    assert %{^target => %{"connect" => false}} = offered()
  end

  test "a connected device stays with the server while it is away", %{mcp: mcp} do
    {:ok, _link} = MCP.connect(mcp, board("rebooting"))

    MCP.sync(mcp, [])
    assert %{"rebooting.local" => %{"connect" => true}} = offered()

    MCP.disconnect(mcp, "rebooting.local")
    assert offered() == %{}
  end

  test "an unknown host can be connected by hand", %{mcp: mcp} do
    printer = board("printer", %{nerves?: false})
    MCP.sync(mcp, [printer])
    {:ok, _server} = MCP.start(mcp)
    assert offered() == %{}

    assert {:ok, _link} = MCP.connect(mcp, printer)
    MCP.sync(mcp, [printer])

    assert %{"printer.local" => %{"connect" => true}} = offered()
  end

  test "what an agent connects and disconnects is taken up", %{mcp: mcp} do
    a = device("a").target
    b = device("b").target
    MCP.sync(mcp, [device("a"), device("b")])
    {:ok, _link} = MCP.connect(mcp, device("a"))
    Phoenix.PubSub.subscribe(NervesDesktop.PubSub, MCP.topic())

    :ok = NervesMCP.connect_device(@server, b)
    :ok = NervesMCP.disconnect_device(@server, a)
    MCP.sync(mcp, [device("a"), device("b")])

    assert_receive {:mcp_changed, links}
    assert Map.keys(links) == [b]
    assert Map.keys(MCP.links(mcp)) == [b]
    assert %{^a => %{"connect" => false}, ^b => %{"connect" => true}} = offered()
  end

  test "a device is up once it answers, not when its link opens" do
    config = %{
      "devices" => Map.new(["answers", "silent"], &{&1, %{"type" => "uart", "port" => &1}})
    }

    assert MCP.up(@server) == MapSet.new()

    {:ok, _server} =
      NervesMCP.start_server(@server, config: config, port: @ports, transport: FakeTransport)

    assert MCP.up(@server) == MapSet.new()

    for target <- ["answers", "silent"], do: DeviceProbe.refresh({@server, target}, 100)

    assert {:ok, [%{link: :connected}, %{link: :connected}]} = NervesMCP.devices(@server)
    assert MCP.up(@server) == MapSet.new(["answers"])

    :ok = NervesMCP.disconnect_device(@server, "answers")
    assert MCP.up(@server) == MapSet.new()
  end

  test "reopening the app brings the server back on its port with its links", context do
    %{mcp: mcp, tmp_dir: tmp_dir} = context
    {:ok, _busy} = NervesMCP.start_server(:in_the_way, port: 23_700)
    on_exit(fn -> NervesMCP.stop_server(:in_the_way) end)

    {:ok, a} = MCP.connect(mcp, device("a"))
    {:ok, _b} = MCP.connect(mcp, device("b"))
    MCP.disconnect(mcp, device("b").target)
    assert a.port == 23_701

    quit_app()
    NervesMCP.stop_server(:in_the_way)

    mcp = start_mcp(tmp_dir)

    assert MCP.server(mcp) == %{port: 23_701, url: "http://localhost:23701/mcp"}
    assert MCP.links(mcp) == %{device("a").target => a}
  end

  test "a server that was stopped stays off when the app is reopened", context do
    %{mcp: mcp, tmp_dir: tmp_dir} = context
    {:ok, a} = MCP.connect(mcp, device("a"))
    MCP.stop(mcp)
    assert MCP.links(mcp) == %{}

    quit_app()
    mcp = start_mcp(tmp_dir)

    assert MCP.server(mcp) == nil
    assert {:ok, _server} = MCP.start(mcp)
    assert MCP.links(mcp) == %{device("a").target => a}
  end

  test "takes over the servers that ran per device before there was one", context do
    %{tmp_dir: tmp_dir} = context
    quit_app()

    File.write!(
      Path.join(tmp_dir, "mcp.json"),
      Jason.encode!(%{
        ports: %{device("a").target => 23_704},
        enabled: [%{target: device("a").target, type: "uart", product: nil}]
      })
    )

    mcp = start_mcp(tmp_dir)

    assert %{port: 23_700} = MCP.server(mcp)
    assert Map.keys(MCP.links(mcp)) == [device("a").target]
  end

  test "keeps a device's output in a file that outlives its link", context do
    %{mcp: mcp, tmp_dir: tmp_dir} = context
    target = device("a").target
    log = Path.join([tmp_dir, "logs", "nerves-desktop-mcp-a.log"])

    assert MCP.log_path(target, Path.join(tmp_dir, "logs")) == nil
    assert {:ok, %{log: ^log}} = MCP.connect(mcp, device("a"))
    assert %{^target => %{log: ^log}} = MCP.links(mcp)

    MCP.disconnect(mcp, target)
    assert MCP.log_path(target, Path.join(tmp_dir, "logs")) == log
  end

  test "tells whoever is watching that a log grew", %{tmp_dir: tmp_dir} do
    log = Path.join(tmp_dir, "watched.log")
    Phoenix.PubSub.subscribe(NervesDesktop.PubSub, MCP.log_topic("watched"))

    MCP.record("watched", log, "iex(1)> ")

    assert_receive {:mcp_log, "watched"}
    assert File.read!(log) == "iex(1)> "
  end

  test "starts a log over once it has grown large", %{mcp: mcp, tmp_dir: tmp_dir} do
    log = Path.join([tmp_dir, "logs", "nerves-desktop-mcp-a.log"])
    File.mkdir_p!(Path.dirname(log))
    File.write!(log, :binary.copy("x", 5_000_001))

    {:ok, _link} = MCP.connect(mcp, device("a"))

    assert File.read!(log) == ""
  end

  test "broadcasts when the server or its links change", %{mcp: mcp} do
    Phoenix.PubSub.subscribe(NervesDesktop.PubSub, MCP.topic())

    {:ok, _server} = MCP.start(mcp)
    assert_receive {:mcp_changed, links} when links == %{}

    {:ok, link} = MCP.connect(mcp, device("a"))
    assert_receive {:mcp_changed, %{"/dev/nerves-desktop-mcp-a" => ^link}}

    MCP.stop(mcp)
    assert_receive {:mcp_changed, links} when links == %{}
  end

  test "builds the command that adds the server to an agent" do
    url = "http://localhost:13000/mcp"

    assert MCP.add_command(:claude_code, url) ==
             "claude mcp add --transport http nerves-desktop http://localhost:13000/mcp"

    assert MCP.add_command(:codex, url) ==
             "codex mcp add nerves-desktop --url http://localhost:13000/mcp"
  end

  test "a missing or damaged state file starts from nothing", %{tmp_dir: tmp_dir} do
    quit_app()
    File.write!(Path.join(tmp_dir, "mcp.json"), "not json")

    mcp = start_mcp(tmp_dir)

    assert MCP.server(mcp) == nil
    assert MCP.links(mcp) == %{}
  end
end

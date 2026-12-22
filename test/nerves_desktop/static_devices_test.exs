defmodule NervesDesktop.StaticDevicesTest do
  use ExUnit.Case, async: true

  alias NervesDesktop.StaticDevices

  @moduletag :tmp_dir

  defp start(tmp_dir) do
    start_supervised!({StaticDevices, name: nil, path: Path.join(tmp_dir, "devices.json")})
  end

  setup %{tmp_dir: tmp_dir} do
    {:ok, devices: start(tmp_dir)}
  end

  test "an added device is listed", %{devices: devices} do
    assert {:ok, %{host: "10.0.0.5", name: "Bench"}} =
             StaticDevices.add(devices, " 10.0.0.5 ", " Bench ")

    assert {:ok, %{host: "board.example.com", name: nil}} =
             StaticDevices.add(devices, "Board.Example.com", "")

    assert [%{host: "10.0.0.5", name: "Bench"}, %{host: "board.example.com", name: nil}] =
             StaticDevices.list(devices)
  end

  test "a device cannot be added twice", %{devices: devices} do
    {:ok, _entry} = StaticDevices.add(devices, "board.local", nil)

    assert StaticDevices.add(devices, "BOARD.local", nil) == {:error, :already_added}
  end

  test "only hostnames and IP addresses are accepted", %{devices: devices} do
    assert StaticDevices.add(devices, "  ", nil) == {:error, :blank}

    for host <- ["-oProxyCommand=x", "board local", "board;reboot", "root@board", "board..local"] do
      assert StaticDevices.add(devices, host, nil) == {:error, :invalid}
    end

    assert {:ok, _entry} = StaticDevices.add(devices, "fd00::1", nil)
    assert length(StaticDevices.list(devices)) == 1
  end

  test "a removed device is no longer listed", %{devices: devices} do
    {:ok, _entry} = StaticDevices.add(devices, "board.local", nil)

    assert StaticDevices.remove(devices, "board.local") == :ok
    assert StaticDevices.list(devices) == []
  end

  test "reopening the app brings the added devices back", %{devices: devices, tmp_dir: tmp_dir} do
    {:ok, bench} = StaticDevices.add(devices, "10.0.0.5", "Bench")
    {:ok, _entry} = StaticDevices.add(devices, "gone.local", nil)
    StaticDevices.remove(devices, "gone.local")

    stop_supervised!(StaticDevices)

    assert %DateTime{} = bench.added_at
    assert StaticDevices.list(start(tmp_dir)) == [bench]
  end

  test "a device saved without the time it was added is still listed", %{tmp_dir: tmp_dir} do
    stop_supervised!(StaticDevices)
    File.write!(Path.join(tmp_dir, "devices.json"), ~s({"devices": [{"host": "10.0.0.5"}]}))

    assert [%{host: "10.0.0.5", added_at: nil}] = StaticDevices.list(start(tmp_dir))
  end

  test "a damaged file is treated as empty", %{tmp_dir: tmp_dir} do
    stop_supervised!(StaticDevices)
    File.write!(Path.join(tmp_dir, "devices.json"), "{not json")

    assert StaticDevices.list(start(tmp_dir)) == []
  end

  describe "merge/2" do
    @discovered %{
      id: "network:nerves-1234.local",
      name: "nerves-1234",
      hostname: "nerves-1234.local",
      target: "nerves-1234.local",
      ip: "192.168.1.20",
      type: :network,
      nerves?: true
    }

    test "lists added devices that discovery did not find" do
      assert [device, @discovered] =
               StaticDevices.merge([@discovered], [%{host: "10.0.0.5", name: "Bench"}])

      assert %{
               id: "network:10.0.0.5",
               name: "Bench",
               target: "10.0.0.5",
               ip: "10.0.0.5",
               type: :network,
               static_host: "10.0.0.5"
             } = device

      refute NervesDesktop.Device.unknown?(device)
    end

    test "puts added devices first in the order they were added" do
      other = %{@discovered | id: "other", target: "other", hostname: "other", ip: nil}

      entries =
        for host <- ["10.0.0.5", "nerves-1234.local", "10.0.0.6"], do: %{host: host, name: nil}

      assert [other, @discovered] |> StaticDevices.merge(entries) |> Enum.map(& &1.id) ==
               ["network:10.0.0.5", "network:nerves-1234.local", "network:10.0.0.6", "other"]
    end

    test "names a device after its host when it was given no name" do
      assert [%{name: "board.example.com", hostname: "board.example.com", ip: nil}] =
               StaticDevices.merge([], [%{host: "board.example.com", name: nil}])
    end

    test "marks a discovered device instead of listing it twice" do
      for host <- ["nerves-1234.local", "192.168.1.20"] do
        entry = %{host: host, name: nil, added_at: ~U[2026-11-12 10:00:00Z]}
        assert [device] = StaticDevices.merge([@discovered], [entry])

        assert device ==
                 Map.merge(@discovered, %{static_host: host, added_at: entry.added_at})
      end
    end

    test "an added name replaces the discovered one" do
      assert [%{name: "Bench", id: "network:nerves-1234.local"}] =
               StaticDevices.merge([@discovered], [%{host: "192.168.1.20", name: "Bench"}])
    end

    test "an unknown host that was added counts as known" do
      printer = %{@discovered | nerves?: false}
      assert NervesDesktop.Device.unknown?(printer)

      assert [device] = StaticDevices.merge([printer], [%{host: "192.168.1.20", name: nil}])
      refute NervesDesktop.Device.unknown?(device)
    end

    test "leaves serial devices alone" do
      uart = %{
        id: "uart:ttyUSB0",
        name: "FTDI",
        hostname: "ttyusb0",
        target: "ttyusb0",
        type: :uart
      }

      assert [%{id: "network:ttyusb0"}, ^uart] =
               StaticDevices.merge([uart], [%{host: "ttyusb0", name: nil}])
    end
  end
end

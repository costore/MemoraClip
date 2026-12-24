"""Transport invariants common to an old Clip and a control-only 1.1 device."""
import asyncio
from types import SimpleNamespace

import pytest

from clip import ClipClient, CommandError
from clip.exceptions import CommandTimeoutError, ConnectionError, ProtocolError
from clip.protocol import COMMAND_UUID, RESPONSE_UUID
from clip.transports.ble import BleTransport


class ControlOnly:
    def __init__(self, *_args, **_kwargs):
        self.is_connected = False
        self.notify = None
        self.sent = 0
        self.answer = b'{"ok":true}'
        self.services = SimpleNamespace(
            get_characteristic=lambda uuid: SimpleNamespace(max_write_without_response_size=20)
        )

    async def connect(self):
        self.is_connected = True

    async def start_notify(self, uuid, callback):
        assert uuid == RESPONSE_UUID and self.notify is None
        self.notify = callback

    async def stop_notify(self, uuid):
        assert uuid == RESPONSE_UUID
        self.notify = None

    async def disconnect(self):
        self.is_connected = False

    async def write_gatt_char(self, uuid, data, response):
        assert uuid == COMMAND_UUID and not response
        self.sent += 1
        if self.answer:
            for part in (self.answer[:4], self.answer[4:]):
                self.notify(None, part)


async def connect():
    transport = BleTransport()
    client = await transport._open_client(ControlOnly, "test")
    transport._client = client
    transport._connected = True
    return transport, client


@pytest.mark.asyncio
async def test_only_control_for_old_and_new_clip():
    transport, radio = await connect()
    assert (await transport.send_command("AT+VERSION", timeout=1))["ok"]
    assert radio.sent == 1
    await transport.disconnect()
    assert not radio.is_connected and radio.notify is None


@pytest.mark.asyncio
async def test_reject_legacy_payloads_and_oversized_commands_before_writing():
    transport, radio = await connect()
    for cmd in ("AT+DOWNLOAD=x", "AT+List?1", "at+marks", "AT+WSTA?", "AT+WiFi=on",
                "AT+WIFICFG=x", "AT+UDP?", "AT+PAIR=reset", "AT+Start=rTc", "AT+RTC",
                "AT+VIS", "AT+STREAM", " AT+LIST", "AT+UP?\nAT+LIST", "AT+UP?\x00",
                "AT+NAME=" + "界" * 5, "AT+CFG=" + "1" * 249):
        with pytest.raises(ProtocolError):
            await transport.send_command(cmd, timeout=1)
    assert not radio.sent
    for cmd in ("AT+WIFI=off", "AT+NET?", "AT+UP?", "AT+WSCAN", "AT+PAIR?", "AT+START=normal"):
        await transport.send_command(cmd, timeout=1)
    assert radio.sent == 6


@pytest.mark.asyncio
async def test_timeout_cancellation_and_rejection_do_not_echo_secret():
    transport, radio = await connect()
    radio.answer = b'{"ok":false,"msg":"bad abc123","echo":"abc123"}'
    client = ClipClient(transport)
    with pytest.raises(CommandError) as error:
        await client.request("AT+CFG=D,0,abc123")
    assert "abc123" not in repr((str(error.value), vars(error.value)))
    radio.answer = None
    with pytest.raises(CommandTimeoutError) as timeout:
        await client.request("AT+OWN=012345", timeout=0.01)
    assert "012345" not in str(timeout.value)
    with pytest.raises(ConnectionError):
        await client.request("AT+VERSION")
    transport, radio = await connect()
    radio.answer = None
    task = asyncio.create_task(transport.send_command("AT+FWUP=123456", timeout=5))
    await asyncio.sleep(0)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    with pytest.raises(ConnectionError):
        await transport.send_command("AT+GSTAT", timeout=0.01)


@pytest.mark.asyncio
async def test_legacy_transport_cannot_send_plaintext_to_a_clip(tmp_path):
    from clip.sync_server import LanSyncServer
    from clip.transports.udp import UdpTransport

    with pytest.raises(ProtocolError, match="loopback"):
        await UdpTransport("192.0.2.1").connect()
    with pytest.raises(ProtocolError, match="loopback"):
        await LanSyncServer(tmp_path, bind="0.0.0.0").start()
    with pytest.raises(ProtocolError, match="encrypted"):
        await UdpTransport("127.0.0.1").send_command("AT+CFG=C", timeout=1)

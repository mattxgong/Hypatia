"""Phase 10.4: the computer advertises itself on the LAN with mDNS."""

from __future__ import annotations

import ipaddress

import pytest
from zeroconf import ServiceInfo

from app.services import discovery

FINGERPRINT = "AB" * 32


class _FakeZeroconf:
    """Records what would have been sent on the network."""

    def __init__(self, **_: object) -> None:
        self.calls: list[tuple[str, ServiceInfo | None]] = []

    async def async_register_service(
        self, info: ServiceInfo, allow_name_change: bool = False
    ) -> None:
        assert allow_name_change
        self.calls.append(("register", info))

    async def async_update_service(self, info: ServiceInfo) -> None:
        self.calls.append(("update", info))

    async def async_unregister_service(self, info: ServiceInfo) -> None:
        self.calls.append(("unregister", info))

    async def async_close(self) -> None:
        self.calls.append(("close", None))


def _addresses(info: ServiceInfo) -> list[str]:
    return [str(ipaddress.ip_address(a)) for a in info.addresses]


def test_the_record_carries_the_port_addresses_and_a_fingerprint_id(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(discovery.socket, "gethostname", lambda: "Matt's Laptop.home")

    info = discovery._service_info(8765, FINGERPRINT, ["192.168.0.101", "10.0.0.2"])

    assert info.type == "_hypatia._tcp.local."
    assert info.name == "Hypatia on Matt's Laptop._hypatia._tcp.local."
    assert info.server == "hypatia-matt-s-laptop.local."
    assert info.port == 8765
    assert _addresses(info) == ["192.168.0.101", "10.0.0.2"]
    assert info.properties[b"fp"] == b"abababababababab"


async def test_it_follows_address_changes_and_goes_away_when_stopped(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    zeroconf = _FakeZeroconf()
    monkeypatch.setattr(discovery, "AsyncZeroconf", lambda **_: zeroconf)
    addresses = ["131.159.204.128"]
    monkeypatch.setattr(discovery.remote_access, "lan_addresses", lambda: list(addresses))

    advertiser = discovery.Advertiser(8765, FINGERPRINT)
    await advertiser.start()
    await advertiser._update()  # unchanged: nothing sent
    addresses[:] = ["192.168.0.101"]  # the laptop moved networks
    await advertiser._update()
    await advertiser.stop()

    kinds = [kind for kind, _ in zeroconf.calls]
    assert kinds == ["register", "update", "unregister", "close"]
    registered, updated = zeroconf.calls[0][1], zeroconf.calls[1][1]
    assert registered is not None and updated is not None
    assert _addresses(updated) == ["192.168.0.101"]
    assert updated.name == registered.name


async def test_no_multicast_is_not_an_error(monkeypatch: pytest.MonkeyPatch) -> None:
    def _refuse(**_: object) -> None:
        raise OSError("no multicast here")

    monkeypatch.setattr(discovery, "AsyncZeroconf", _refuse)
    advertiser = discovery.Advertiser(8765, FINGERPRINT)

    await advertiser.start()
    await advertiser.stop()

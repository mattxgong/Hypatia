"""Advertise remote access on the LAN with mDNS (Phase 10.4).

A laptop that changes networks gets new addresses, and a phone paired on the
old network can't find it. While remote access is on, this advertises
``_hypatia._tcp`` with the HTTPS port and the current LAN addresses, which it
re-checks every half minute. The TXT record carries a short ID from the
certificate fingerprint, so a phone can pick out its own computer among
several. A phone still trusts only the certificate it pinned: an advertiser
claiming the ID with another certificate fails the TLS check.
"""

from __future__ import annotations

import asyncio
import contextlib
import ipaddress
import re
import socket

from zeroconf import IPVersion, ServiceInfo
from zeroconf.asyncio import AsyncZeroconf

from app.services import remote_access
from app.utils.logging import get_logger

logger = get_logger()

SERVICE_TYPE = "_hypatia._tcp.local."

#: Hex characters of the certificate's SHA-256 put in the TXT record.
FINGERPRINT_ID_LENGTH = 16

_REFRESH_SECONDS = 30


def fingerprint_id(cert_sha256: str) -> str:
    return cert_sha256.lower()[:FINGERPRINT_ID_LENGTH]


def _service_info(
    port: int, cert_sha256: str, addresses: list[str], name: str | None = None
) -> ServiceInfo:
    host = socket.gethostname().split(".")[0] or "computer"
    return ServiceInfo(
        SERVICE_TYPE,
        name or f"Hypatia on {host}.{SERVICE_TYPE}",
        port=port,
        addresses=[ipaddress.ip_address(a).packed for a in addresses],
        properties={"fp": fingerprint_id(cert_sha256), "v": "1"},
        # A host name must be letters, digits and hyphens.
        server=f"hypatia-{re.sub('[^a-z0-9-]+', '-', host.lower()).strip('-')}.local.",
    )


class Advertiser:
    """Advertises until stopped, following address changes."""

    def __init__(self, port: int, cert_sha256: str) -> None:
        self._port = port
        self._cert_sha256 = cert_sha256
        self._zeroconf: AsyncZeroconf | None = None
        self._info: ServiceInfo | None = None
        self._addresses: list[str] = []
        self._task: asyncio.Task[None] | None = None

    async def start(self) -> None:
        try:
            self._zeroconf = AsyncZeroconf(ip_version=IPVersion.V4Only)
            await self._update()
        except OSError as exc:
            # No multicast (some VPNs, locked-down networks): stored addresses
            # and Tailscale still work.
            logger.warning("mdns_unavailable", error=str(exc))
            await self.stop()
            return
        self._task = asyncio.create_task(self._follow())

    async def _update(self) -> None:
        assert self._zeroconf is not None
        addresses = await asyncio.to_thread(remote_access.lan_addresses)
        if addresses == self._addresses and self._info is not None:
            return
        if self._info is None:
            info = _service_info(self._port, self._cert_sha256, addresses)
            # Another Hypatia on the LAN may have the name: take "(2)".
            await self._zeroconf.async_register_service(info, allow_name_change=True)
        else:
            info = _service_info(self._port, self._cert_sha256, addresses, self._info.name)
            await self._zeroconf.async_update_service(info)
        self._info = info
        self._addresses = addresses
        logger.info("mdns_advertised", name=info.name, addresses=addresses, port=self._port)

    async def _follow(self) -> None:
        while True:
            await asyncio.sleep(_REFRESH_SECONDS)
            try:
                await self._update()
            except Exception:
                logger.exception("mdns_refresh_failed")

    async def stop(self) -> None:
        if self._task is not None:
            self._task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self._task
            self._task = None
        if self._zeroconf is not None:
            with contextlib.suppress(Exception):
                if self._info is not None:
                    await self._zeroconf.async_unregister_service(self._info)
                await self._zeroconf.async_close()
            self._zeroconf = None
            self._info = None

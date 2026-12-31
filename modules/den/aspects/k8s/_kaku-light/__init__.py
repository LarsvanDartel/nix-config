"""kaku_light — KlikAanKlikUit dimmers as light entities with brightness.

The built-in klik_aan_klik_uit integration only exposes on/off switches, while
the dimmers accept an exact level (a 36-bit dim frame). This component sends
those frames through a radio_frequency transmitter.
"""

from __future__ import annotations

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import Platform
from homeassistant.core import HomeAssistant

DOMAIN = "kaku_light"
PLATFORMS = [Platform.LIGHT]


async def async_setup_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Set up the light from a config entry."""
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Unload the light."""
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)

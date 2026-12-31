"""kaku_light — KlikAanKlikUit dimmers as light entities with brightness.

The built-in klik_aan_klik_uit integration only exposes on/off switches, while
the dimmers accept an exact level. This component sends those frames through a
radio_frequency transmitter.
"""

from __future__ import annotations

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import Platform
from homeassistant.core import HomeAssistant
from homeassistant.helpers import device_registry as dr, entity_registry as er

from .const import CONF_CHANNEL, CONF_DEVICE_ID, DOMAIN

PLATFORMS = [Platform.LIGHT]


async def async_migrate_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Drop decimals from the unique id and key entity and device on the entry."""
    if entry.version > 2:
        return False
    if entry.version == 1:
        device_id = int(entry.data[CONF_DEVICE_ID])
        channel = int(entry.data[CONF_CHANNEL])
        code = f"{device_id}_{channel}"

        entities = er.async_get(hass)
        # Version 1 shipped beside a YAML platform that left an entity without an entry.
        orphan = entities.async_get_entity_id("light", DOMAIN, f"{DOMAIN}_{code}")
        if orphan and entities.async_get(orphan).config_entry_id is None:
            entities.async_remove(orphan)
        for entity in er.async_entries_for_config_entry(entities, entry.entry_id):
            entities.async_update_entity(
                entity.entity_id, new_unique_id=entry.entry_id
            )

        devices = dr.async_get(hass)
        for device in dr.async_entries_for_config_entry(devices, entry.entry_id):
            devices.async_update_device(
                device.id,
                new_identifiers={(DOMAIN, entry.entry_id)},
                entry_type=None,
            )

        hass.config_entries.async_update_entry(entry, unique_id=code, version=2)
    return True


async def async_setup_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Set up the light from a config entry."""
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Unload the light."""
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)

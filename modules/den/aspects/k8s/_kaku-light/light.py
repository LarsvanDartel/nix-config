"""Light platform for kaku_light."""

import logging

from homeassistant.components.light import (
    ATTR_BRIGHTNESS,
    ColorMode,
    LightEntity,
)
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.device_registry import DeviceEntryType, DeviceInfo
from homeassistant.helpers.restore_state import RestoreEntity
from rf_protocols.commands.kaku import KakuCommand

from homeassistant.components.radio_frequency.helpers import async_send_command

from .const import CONF_CHANNEL, CONF_DEVICE_ID, CONF_TRANSMITTER, DOMAIN

_LOGGER = logging.getLogger(__name__)


async def async_setup_entry(
    hass: HomeAssistant,
    entry: ConfigEntry,
    async_add_entities,
) -> None:
    """Set up the KlikAanKlikUit dimmer light from a config entry."""
    async_add_entities([KakuLight(entry)])


class KakuLight(LightEntity, RestoreEntity):
    """A KlikAanKlikUit dimmer, driven with explicit dim frames."""

    _attr_assumed_state = True
    _attr_color_mode = ColorMode.BRIGHTNESS
    _attr_should_poll = False
    _attr_supported_color_modes = {ColorMode.BRIGHTNESS}

    def __init__(self, entry: ConfigEntry) -> None:
        """Initialize the light."""
        self._transmitter = entry.data[CONF_TRANSMITTER]
        self._device_id = entry.data[CONF_DEVICE_ID]
        self._channel = entry.data[CONF_CHANNEL]
        self._attr_unique_id = f"kaku_light_{self._device_id}_{self._channel}"
        self._attr_name = entry.title
        self._attr_device_info = DeviceInfo(
            identifiers={(DOMAIN, self._attr_unique_id)},
            name=entry.title,
            manufacturer="KlikAanKlikUit",
            entry_type=DeviceEntryType.SERVICE,
        )

    async def async_added_to_hass(self) -> None:
        """Restore the last known brightness."""
        if last := await self.async_get_last_state():
            self._attr_brightness = last.attributes.get(ATTR_BRIGHTNESS)

    def _command(self, **kwargs) -> KakuCommand:
        # The number selector stores floats; the protocol needs ints.
        return KakuCommand(
            id=int(self._device_id),
            channel=int(self._channel),
            group=False,
            **kwargs,
        )

    async def async_turn_on(self, **kwargs) -> None:
        """Turn on, at the requested brightness or the last one."""
        brightness = kwargs.get(ATTR_BRIGHTNESS) or self._attr_brightness or 255
        # 16 levels; 0% would equal off, and the dimmer's minimum is step 1.
        step = max(1, round(brightness / 255 * 15))
        await async_send_command(
            self.hass,
            self._transmitter,
            self._command(dimlevel=round(step * 100 / 15)),
        )
        self._attr_brightness = round(step * 255 / 15)
        self._attr_is_on = True
        self.async_write_ha_state()

    async def async_turn_off(self, **kwargs) -> None:
        """Turn off."""
        await async_send_command(
            self.hass,
            self._transmitter,
            self._command(on=False),
        )
        self._attr_is_on = False
        self.async_write_ha_state()

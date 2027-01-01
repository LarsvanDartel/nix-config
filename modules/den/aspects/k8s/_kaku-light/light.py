"""kaku_light light platform — one dimmer as a light with 16 levels."""

from typing import Any

from homeassistant.components.light import ATTR_BRIGHTNESS, ColorMode, LightEntity
from homeassistant.components.radio_frequency.helpers import (
    RadioFrequencyTransmitterConsumerEntity,
)
from homeassistant.config_entries import ConfigEntry
from homeassistant.const import STATE_OFF, STATE_ON
from homeassistant.core import HomeAssistant
from homeassistant.helpers.device_registry import DeviceInfo
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.restore_state import RestoredExtraData, RestoreEntity
from rf_protocols.commands.kaku import KakuCommand

from .const import CONF_CHANNEL, CONF_DEVICE_ID, CONF_TRANSMITTER, DOMAIN

PARALLEL_UPDATES = 1


async def async_setup_entry(
    hass: HomeAssistant,
    entry: ConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    """Set up the KlikAanKlikUit dimmer light from a config entry."""
    async_add_entities([KakuLight(entry)])


class KakuLight(RadioFrequencyTransmitterConsumerEntity, LightEntity, RestoreEntity):
    """A KlikAanKlikUit dimmer, driven with explicit dim frames."""

    _attr_assumed_state = True
    _attr_color_mode = ColorMode.BRIGHTNESS
    _attr_has_entity_name = True
    _attr_name = None
    _attr_supported_color_modes = {ColorMode.BRIGHTNESS}

    def __init__(self, entry: ConfigEntry) -> None:
        """Initialize the light."""
        self._rf_transmitter_entity_id = entry.data[CONF_TRANSMITTER]
        # Version 1 stored floats, and HA skips rewriting data that compares equal.
        self._device_id = int(entry.data[CONF_DEVICE_ID])
        self._channel = int(entry.data[CONF_CHANNEL])
        self._attr_unique_id = entry.entry_id
        self._attr_device_info = DeviceInfo(
            identifiers={(DOMAIN, entry.entry_id)},
            name=entry.title,
            manufacturer="KlikAanKlikUit",
        )

    async def async_added_to_hass(self) -> None:
        """Track the transmitter and restore the last state."""
        await super().async_added_to_hass()
        if last := await self.async_get_last_state():
            if last.state in (STATE_ON, STATE_OFF):
                self._attr_is_on = last.state == STATE_ON
            self._attr_brightness = last.attributes.get(ATTR_BRIGHTNESS)
        # The state reads "unavailable" without a transmitter and drops brightness while off.
        if extra := await self.async_get_last_extra_data():
            stored = extra.as_dict()
            self._attr_brightness = stored[ATTR_BRIGHTNESS]
            self._attr_is_on = stored.get("is_on", self._attr_is_on)

    @property
    def extra_restore_state_data(self) -> RestoredExtraData:
        """Keep on/off and brightness across restarts and reloads."""
        return RestoredExtraData(
            {ATTR_BRIGHTNESS: self._attr_brightness, "is_on": self._attr_is_on}
        )

    async def _send(self, **kwargs: Any) -> None:
        await self._send_command(
            KakuCommand(
                id=self._device_id, channel=self._channel, group=False, **kwargs
            )
        )

    async def async_turn_on(self, **kwargs: Any) -> None:
        """Turn on, at the requested brightness or the last one."""
        brightness = kwargs.get(ATTR_BRIGHTNESS) or self._attr_brightness or 255
        # Dim levels 0-15; level 0 reports as brightness 1, HA's lowest "on".
        step = round(brightness * 15 / 255)
        await self._send(dimlevel=round(step * 100 / 15))
        self._attr_brightness = max(1, step * 17)
        self._attr_is_on = True
        self.async_write_ha_state()

    async def async_turn_off(self, **kwargs: Any) -> None:
        """Turn off."""
        await self._send(on=False)
        self._attr_is_on = False
        self.async_write_ha_state()

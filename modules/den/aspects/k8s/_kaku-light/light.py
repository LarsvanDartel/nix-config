"""Light platform for kaku_light."""

import logging

from homeassistant.components.light import (
    ATTR_BRIGHTNESS,
    ColorMode,
    LightEntity,
)
from homeassistant.helpers.typing import ConfigType
from homeassistant.const import CONF_NAME
from homeassistant.core import HomeAssistant
from homeassistant.helpers.restore_state import RestoreEntity
import homeassistant.helpers.config_validation as cv
from rf_protocols.commands.kaku import KakuCommand

from homeassistant.components.radio_frequency.helpers import async_send_command

import voluptuous as vol

_LOGGER = logging.getLogger(__name__)

PLATFORM_SCHEMA = cv.PLATFORM_SCHEMA.extend(
    {
        vol.Required(CONF_NAME): cv.string,
        vol.Required("transmitter"): cv.string,
        vol.Required("device_id"): cv.positive_int,
        vol.Optional("channel", default=1): cv.positive_int,
    }
)


async def async_setup_platform(
    hass: HomeAssistant,
    config: ConfigType,
    async_add_entities,
    discovery_info=None,
) -> None:
    """Set up the KlikAanKlikUit dimmer light from YAML."""
    async_add_entities([KakuLight(hass, config)])


class KakuLight(LightEntity, RestoreEntity):
    """A KlikAanKlikUit dimmer, driven with explicit dim frames."""

    _attr_assumed_state = True
    _attr_color_mode = ColorMode.BRIGHTNESS
    _attr_supported_color_modes = {ColorMode.BRIGHTNESS}
    _attr_should_poll = False

    def __init__(self, hass: HomeAssistant, config: ConfigEntry) -> None:
        """Initialize the light."""
        self._attr_name = config[CONF_NAME]
        self._transmitter = config["transmitter"]
        self._device_id = config["device_id"]
        self._channel = config["channel"]
        self._attr_unique_id = f"kaku_light_{self._device_id}_{self._channel}"

    async def async_added_to_hass(self) -> None:
        """Restore the last known brightness."""
        if last := await self.async_get_last_state():
            self._attr_brightness = last.attributes.get(ATTR_BRIGHTNESS)

    def _command(self, **kwargs) -> KakuCommand:
        return KakuCommand(
            id=self._device_id,
            channel=self._channel,
            group=False,
            **kwargs,
        )

    async def async_turn_on(self, **kwargs) -> None:
        """Turn on, at the requested brightness or the last one."""
        brightness = kwargs.get(ATTR_BRIGHTNESS) or self._attr_brightness or 255
        # 16 levels, 0% would equal off; the dimmer's minimum is step 1.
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

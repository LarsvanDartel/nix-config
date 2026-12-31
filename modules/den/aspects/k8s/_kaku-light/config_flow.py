"""Config flow for kaku_light."""

from __future__ import annotations

from typing import Any

from homeassistant import config_entries
from homeassistant.const import CONF_NAME
from homeassistant.core import callback
from homeassistant.helpers.selector import (
    EntitySelector,
    EntitySelectorConfig,
    NumberSelector,
    NumberSelectorConfig,
)
import voluptuous as vol

from .const import CONF_CHANNEL, CONF_DEVICE_ID, CONF_TRANSMITTER

DEFAULT_TRANSMITTER = (
    "radio_frequency.living_room_rf_proxy_339ab0_rf_proxy_transmitter"
)


class KakuLightFlowHandler(config_entries.ConfigFlow, domain="kaku_light"):
    """Handle the kaku_light config flow."""

    VERSION = 1

    async def async_step_user(
        self, user_input: dict[str, Any] | None = None
    ) -> config_entries.ConfigFlowResult:
        """Ask for the transmitter and the remote's code."""
        if user_input is not None:
            await self.async_set_unique_id(
                f"{user_input[CONF_DEVICE_ID]}_{user_input[CONF_CHANNEL]}"
            )
            self._abort_if_unique_id_configured()
            return self.async_create_entry(
                title=user_input[CONF_NAME], data=user_input
            )

        schema = vol.Schema(
            {
                vol.Required(CONF_NAME, default="Veranda lights"): str,
                vol.Required(CONF_TRANSMITTER, default=DEFAULT_TRANSMITTER): (
                    EntitySelector(EntitySelectorConfig(domain="radio_frequency"))
                ),
                vol.Required(CONF_DEVICE_ID, default=10765187): NumberSelector(
                    NumberSelectorConfig(min=0, max=67108863, mode="box")
                ),
                vol.Required(CONF_CHANNEL, default=1): NumberSelector(
                    NumberSelectorConfig(min=1, max=16, mode="box")
                ),
            }
        )
        return self.async_show_form(step_id="user", data_schema=schema)

    @staticmethod
    @callback
    def async_get_options_flow(
        config_entry: config_entries.ConfigEntry,
    ) -> KakuLightOptionsFlow:
        """Get the options flow."""
        return KakuLightOptionsFlow(config_entry)


class KakuLightOptionsFlow(config_entries.OptionsFlow):
    """Rename the light without re-pairing."""

    async def async_step_init(
        self, user_input: dict[str, Any] | None = None
    ) -> config_entries.ConfigFlowResult:
        """Ask for a new name."""
        if user_input is not None:
            return self.async_create_entry(title="", data=user_input)
        return self.async_show_form(
            step_id="init",
            data_schema=vol.Schema(
                {
                    vol.Required(
                        CONF_NAME, default=self.config_entry.data[CONF_NAME]
                    ): str,
                }
            ),
        )

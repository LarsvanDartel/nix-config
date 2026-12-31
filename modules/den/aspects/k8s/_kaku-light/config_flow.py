"""kaku_light config flow — asks for the transmitter and the remote's code."""

from __future__ import annotations

from typing import Any

from homeassistant import config_entries
from homeassistant.const import CONF_NAME
from homeassistant.helpers.selector import (
    EntitySelector,
    EntitySelectorConfig,
    NumberSelector,
    NumberSelectorConfig,
)
import voluptuous as vol

from .const import CONF_CHANNEL, CONF_DEVICE_ID, CONF_TRANSMITTER, DOMAIN

SCHEMA = vol.Schema(
    {
        vol.Required(CONF_NAME): str,
        vol.Required(CONF_TRANSMITTER): EntitySelector(
            EntitySelectorConfig(domain="radio_frequency")
        ),
        vol.Required(CONF_DEVICE_ID): NumberSelector(
            NumberSelectorConfig(min=0, max=67108863, mode="box")
        ),
        vol.Required(CONF_CHANNEL): NumberSelector(
            NumberSelectorConfig(min=1, max=16, mode="box")
        ),
    }
)


class KakuLightFlowHandler(config_entries.ConfigFlow, domain=DOMAIN):
    """Handle the kaku_light config flow."""

    VERSION = 2

    async def async_step_user(
        self, user_input: dict[str, Any] | None = None
    ) -> config_entries.ConfigFlowResult:
        """Ask for the transmitter and the remote's code."""
        errors = {}
        if user_input is not None:
            # The number selector returns floats and lets fractions through.
            for key in (CONF_DEVICE_ID, CONF_CHANNEL):
                if user_input[key] % 1:
                    errors[key] = "not_whole"
                else:
                    user_input[key] = int(user_input[key])
            if not errors:
                await self.async_set_unique_id(
                    f"{user_input[CONF_DEVICE_ID]}_{user_input[CONF_CHANNEL]}"
                )
                self._abort_if_unique_id_configured()
                return self.async_create_entry(
                    title=user_input[CONF_NAME], data=user_input
                )

        return self.async_show_form(
            step_id="user",
            data_schema=self.add_suggested_values_to_schema(SCHEMA, user_input),
            errors=errors,
        )

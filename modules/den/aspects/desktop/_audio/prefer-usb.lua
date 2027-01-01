-- prefer-usb.lua — plays over USB when the chosen Bluetooth output is also connected by USB, as a DAC ignores Bluetooth then.

lutils = require ("linking-utils")
log = Log.open_topic ("s-prefer-usb")

-- The two connections share no identifier, only the device's name, in different case.
function isUsbTwin (bluez, other)
  return bluez ["device.api"] == "bluez5"
      and bluez ["media.class"] == "Audio/Sink"
      and other ["media.class"] == "Audio/Sink"
      and other ["device.bus"] == "usb"
      and bluez ["node.description"] ~= nil
      and other ["node.nick"] ~= nil
      and bluez ["node.description"]:lower () == other ["node.nick"]:lower ()
end

-- Streams, including those with a saved or hand-picked target.
SimpleEventHook {
  name = "linking/prefer-usb-target",
  after = { "linking/find-defined-target",
            "linking/find-audio-group-target",
            "linking/find-filter-target",
            "linking/find-media-role-target",
            "linking/find-media-role-sink-target",
            "linking/find-default-target",
            "linking/find-best-target" },
  before = "linking/prepare-link",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-target" },
    },
  },
  execute = function (event)
    local _, om, si, si_props, si_flags, target =
        lutils:unwrap_select_target_event (event)
    if not target then
      return
    end

    local target_props = target:get_associated_proxy ("node").properties
    if target_props ["device.api"] ~= "bluez5" then
      return
    end

    for linkable in om:iterate { type = "SiLinkable" } do
      local node = linkable:get_associated_proxy ("node")
      if node and isUsbTwin (target_props, node.properties)
          and lutils.canLink (si_props, linkable) then
        local compatible, can_passthrough =
            lutils.checkPassthroughCompatibility (si, linkable)
        if compatible then
          log:info (si, "... using USB instead: " .. node.properties ["node.name"])
          si_flags.can_passthrough = can_passthrough
          event:set_data ("target", linkable)
          return
        end
      end
    end
  end
}:register ()

-- The default output, so that volume keys change the one that plays.
SimpleEventHook {
  name = "default-nodes/prefer-usb-default-node",
  after = { "default-nodes/find-selected-default-node",
            "default-nodes/find-stored-default-node",
            "default-nodes/find-best-default-node" },
  before = "default-nodes/apply-default-node",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-default-node" },
      Constraint { "default-node.type", "=", "audio.sink" },
    },
  },
  execute = function (event)
    local available = event:get_data ("available-nodes")
    local selected = event:get_data ("selected-node")
    available = available and available:parse ()
    if not available or not selected then
      return
    end

    local selected_props
    for _, props in ipairs (available) do
      if props ["node.name"] == selected then
        selected_props = props
        break
      end
    end
    if not selected_props then
      return
    end

    for _, props in ipairs (available) do
      if isUsbTwin (selected_props, props) then
        event:set_data ("selected-node", props ["node.name"])
        return
      end
    end
  end
}:register ()

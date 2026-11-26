# services.waydroid

Source: `modules/den/aspects/services/waydroid.nix`. Not included on any host.

## Setup

Waydroid with waydroid-helper, for mobile games such as Clash Royale. First run: `sudo waydroid init -s GAPPS`, register the device for the Play Store ([Waydroid FAQ](https://docs.waydro.id/faq/google-play-certification)), then install libhoudini (ARM translation for Intel CPUs) under waydroid-helper's extensions and run `waydroid session stop`. `/var/lib/waydroid` (images) and `~/.local/share/waydroid` (app data) are persisted.

## Desktop quirks

In Android, set Settings → Apps → Default apps → Digital assistant app to None: the compositor eats Mod+key but passes the bare Mod press and release, which Android 13 treats as a lone Meta tap and opens the assistant.

`waydroid show-full-ui` opens Android as a window that receives the touchscreen through the compositor. lisgd's edge swipes still act over it, so game taps belong away from the screen edges.

Android reads the host clipboard only when its window gains keyboard focus (the vendor image's clipboard HAL caches the `wl_data_device` selection), so copy first, then focus Android. Web views (Google sign-in) offer Paste only once something was copied inside Android this session.

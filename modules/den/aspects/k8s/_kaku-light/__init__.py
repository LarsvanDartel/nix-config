"""kaku_light — KlikAanKlikUit dimmers as light entities with brightness.

The built-in klik_aan_klik_uit integration only exposes on/off switches, while
the dimmers accept an exact level (a 36-bit dim frame). This component sends
those frames through a radio_frequency transmitter.
"""

DOMAIN = "kaku_light"

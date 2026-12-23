# Changelog

## December 2026

- `leds/led-disk.sh` (new): daemon for the six drive LEDs. Blink rate follows the
  throughput, errors are red, a missing drive blinks red, a drive without a pool is blue,
  hot spares count as healthy. `led-update.sh` no longer touches the drive LEDs.
- `leds/led-locate.sh` (new): marks a bay by device name or number for a set time.
- `leds/ugreen-led-lib.sh`: lock around every write to the LED controller.
- `fan/fan-control.py`: fan 2 goes to full speed after three rounds without a GPU
  temperature.

If you update: copy all four files, then add `led-disk.sh` as a POSTINIT command.

## August 2026

- First version: power, network and drive LEDs, two independent fan curves.

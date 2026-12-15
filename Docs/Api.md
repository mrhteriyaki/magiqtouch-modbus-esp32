[Back to Readme](../README.md)


## Web API Access and Control:

A GET Request to the module will return status info in JSON format.
Example of returned output.
```json
{
  "module_name": "ESP32-AIRCON",
  "uptime": "0d 00:05:11",
  "system_power": 0,
  "system_mode": 0,
  "target_temp": 20,
  "target_temp_zone2": 22,
  "evap_mode": 169,
  "evap_fanspeed": 0,
  "heater_mode": 0,
  "heater_fanspeed": 0,
  "heater_therm_temp": 16,
  "heater_zone1_enabled": 0,
  "heater_zone2_enabled": 0,
  "zone1_temp_sensor": 157,
  "zone2_temp_sensor": 20,
  "panel_command_count": 0,
  "automatic_clean_running": 0
}
```

### Status field notes

Observed on two evaporative coolers, each with one MagIQtouch panel and no heater.

| Field | Notes |
|-----------|-----------------|
| automatic_clean_running | Reads 8 while the cooler is unavailable to the panel. Seen with the cooler's power cut at its control board, when the panel shows "cooler not detected" a few seconds later, and during a "water not detected at low probe" fault. system_power and evap_fanspeed read 0 at the same time. All three return to normal when the cooler comes back. |
| evap_mode | Bit 0x10 is set while the panel's quiet mode is limiting the fan speed below the one commanded. evap_fanspeed then reads the limited speed, not the commanded one. The limit itself is set only at the panel and is not in this message. |
| evap_fanspeed | The speed the cooler is running at, 0 when off. |
| target_temp | While the cooler runs, the panel re-asserts its own setpoint about once a second, so temp= only takes effect while the cooler is off or in mode 3. |
| zone1_temp_sensor | 157 means the panel has no reading. |

Sending commands is simple using a POST request in plain/text to the path /command EG: http://192.168.20.112/command
The body should have a single command in the format setting=value

List of available commands, where x is the value.

| Command       | Available Values       | Function       |
|-----------------|----------------|----------------|
| power=x| on/off| System Power On or Off|
| zone1=x| on/off | Enable/Disable Zone 1 for Heater|
| zone2=x| on/off | Enable/Disable Zone 2 for Heater|
| fanspeed=x| 1-10 | Set Fan Speed for Fan, Cooler|
| mode=x| 0-4| Device Mode<br>0 = Fan Mode (External)<br>1 = Fan Mode (Recycle)<br>2 = Cooler (Manual)<br>3 = Cooler (Auto)<br>4 = Heater|
| temp=x| 0-28| Temperature Target for Cooler, Heater (Zone 1)
| temp2=x| 0-28| Temperature Target for Heater Zone 2|
| serial=x| on/off| Enables output of Modbus messages to Serial<br>Works with ModBusLogger tool on Serial message mode.|
| logging=x | 1.2.3.4 / off | Enable UDP stream of modbus messages for logging, supported with ModBusLogger tool.|
| capture=x | on/off | Records modbus messages in memory for reading at /capture. On clears the buffer and starts recording, off stops recording and keeps the buffer. Does not send a command to the panel.|


Additional endpoints are:
| URI Path   | Function       |
|-----------|-----------------|
| /raw | Provides the raw output from the primary information modbus message sent from the panel to the IOT module. |
| /wifi | WiFi Configuration Setup Page |
| /network | Network information |
| /capture | Messages recorded since capture=on, oldest first (see Frame capture below). |
| /wifiupdate | Used by the wifi page to save WiFi settings to the device. |
| /clearsavedwifi | This will clear the saved WiFi settings and restore the default broadcasting AP. |


## Frame capture:

An alternative to the UDP stream for networks where the module cannot open a connection to a logging host, such as an IoT VLAN that is blocked from reaching the LAN. The messages are read with a GET request instead.

Every CRC-valid message on both ports is considered, for every address. A message is kept only when it differs from the last kept message with the same port, address, function and first data byte, so the panel's repeated polls do not fill the buffer. The last 64 kept messages are available.

```json
{
  "enabled": true,
  "total": 37,
  "count": 37,
  "frames": [
    { "seq": 0, "t": 4813, "s": 2, "len": 8, "hex": "EB030B0C000D50E2" }
  ]
}
```

| Field | Meaning |
|-----------|-----------------|
| total | Messages kept since capture=on. When it is over 64, the oldest have been overwritten. |
| seq | Increases by one per kept message. A reader polling /capture can skip the ones it already has. |
| t | Milliseconds since the module started. |
| s | Port the message arrived on: 1 or 2. |
| hex | The whole message, CRC included. |

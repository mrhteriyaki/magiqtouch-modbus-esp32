[Back to Readme](../README.md)


## Web API Access and Control:

A GET request to /api will return status info in JSON format, EG: http://192.168.20.112/api  
Firmware before /api was added returns this from / instead, and returns a 404 error for /api.

Example of returned output.
```json
{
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
  "zone1_temp_sensor": 21.6,
  "zone2_temp_sensor": 20,
  "panel_command_count": 0,
  "automatic_clean_running": 0
}
```
These values come from the control panel's updates to the WiFi module, so evap_fanspeed is the speed set by the panel.
The speed the evap unit is actually running at is available from [/raw](#raw-output).

Details that rarely change, such as names and serial numbers, are at [/systeminfo](#system-information).

### Status field notes
| Field | Note | Status |
|-----------|-----------------|-----------|
| zone1_temp_sensor | The primary control panel's own sensor, in steps of 0.1 degrees. A whole number has no decimal, EG: 22. Updates in every mode, including off. | Observed |
| zone1_temp_sensor | Older firmware used a value that only updates while using a temperature target. On that firmware 157 means no reading, treat it as unknown, not a temperature. | Observed |
| zone2_temp_sensor | Whole degrees only, the second control panel does not send a decimal. | Observed |
| evap_mode | Bit 0x10 is set while the cooler's quiet mode is on, also with the system off. | Observed |
| evap_fanspeed | Reads the limited speed while quiet mode is limiting the fan, not the speed requested. | Reported |
| automatic_clean_running | Also 1 during a pad flush. | Observed |
| target_temp | temp= only takes effect while the cooler is off or in mode 3 (auto). The panel sets its own value again about once a second while the cooler runs in other modes. | Reported |

Reported = from [pull request 10](https://github.com/mrhteriyaki/magiqtouch-modbus-esp32/pull/10) by beja19, measured on two evaporative coolers with one panel each and no heater. Not confirmed on other systems.

## System information
A GET request to /systeminfo returns details that rarely change, so they do not need to be requested as often as /api.
Request it when connecting, again after the module restarts (uptime goes back), and until unit_detection_done is 1.

```json
{
  "module_name": "ESP32-AIRCON",
  "module_mac": "AA:BB:CC:DD:EE:FF",
  "panel_software": "44R0719",
  "evap_detected": 1,
  "evap_model": "EZQ 155",
  "evap_serial": "123456",
  "evap_software": "20R0813",
  "heater_detected": 1,
  "heater_model": "TQ430N",
  "heater_serial": "123456",
  "heater_software": "V1.09",
  "unit_detection_done": 1,
  "zones": 2,
  "zone1_name": "UPSTAIRS",
  "zone2_name": "DOWNSTAIRS"
}
```

| Field | Note |
|-----------|-----------------|
| module_mac | WiFi MAC address, also when using ethernet. |
| panel_software | The panel only sends this when it starts, so it is empty if the module was restarted by itself. |
| evap_model, evap_serial, evap_software | Same values as the panel's About Appliance screen. Only the first cooler is reported. |
| heater_model, heater_serial, heater_software | From the heater information sent by the panel, matches the panel's heater About Appliance screen. |
| evap_detected, heater_detected | Change to 1 when that unit replies to the control panel, and stay set until the module restarts. |
| unit_detection_done | Changes to 1 about 60 seconds after the first unit replies. Before then a 0 can mean the unit has not replied yet. |
| zones | Value set with the zones command or on the control page, 2 unless changed. Zones are not detected. |
| zone1_name, zone2_name | Names set on the control panel. |

Text values are empty after the module starts until the panel sends them, which takes up to about 30 seconds.
module_name, zones, the zone names and the detected values were in /api before /systeminfo was added.

The control page uses the detected values to hide modes for units that are not installed, use "Show all modes" on the page if a unit is not detected correctly.
With zones=1 the control page hides zone 2 and the zone 1 on/off button. It does not change what is sent to the panel, and the zone 2 values are still reported.

## Login
No login is needed unless a password is set at /password. Once set, every page and request needs it except those for logging in and resetting the password.

Send the password with HTTP basic authentication, any username can be used:
```
curl -u admin:yourpassword http://192.168.20.112/api
```
The Authorization header has to be sent with the first request, the module does not ask for it with a WWW-Authenticate header.

| Response | Meaning |
|-----------|-----------------|
| 401 | No password was sent, or it is wrong. |
| 429 | This IP address is banned for 10 minutes after 5 wrong passwords. Retry-After has the seconds left. The correct password is also refused until then. |

- Wrong passwords are counted for each IP address, and forgotten after 10 minutes or a correct password. Requests without a password are not counted.
- Bans are cleared by a module restart or a password reset. Browsers that are already logged in keep working during a ban.
- An integration using an old password is banned after 5 requests. This also affects anything else on the same IP address, so update it when changing the password.

| Request | Description |
|-----------|-----------------|
| GET /login/status | JSON without needing the login: login (true if a password is set), reset_seconds and ban_seconds (time left, 0 = not active). |
| POST /login | password=x as form data, sets the cookie used by the web pages. Lasts 30 days, or until the password is changed. |
| POST /logout | Clears the cookie in this browser. |
| POST /login/reset | Lists the reset entry on the control panel for 10 minutes, see [reset the web login](NewModule.md#reset-the-web-login-from-the-control-panel). Returns error 409 in monitor mode or if the panel is not detected. |
| POST /password | Form data: new=x to set a password (8 to 64 characters) or remove=1 to turn off the login. Also needs current=x if a password is already set. |

## Commands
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
| capture=x | on/off | Record modbus messages in memory, read them from [/capture](#message-capture). On clears any previous messages.|
| monitor=x | on/off | Only pass messages through and listen, the module does not reply to the panel as the WiFi module. Control commands are refused with error 409 until it is turned off, and any waiting command is dropped. Not saved, off after a restart.|
| panelport=x | auto/1/2 | Serial port the control panel is wired to, see [Panel direction](#panel-direction). Saved after restart.|
| zones=x | 1/2 | Number of heater zones on the system, use 1 for systems without zoning. Saved after restart.|
| hold=x | speed / speed,pump / speed,drain / off | Temporary override of the evap unit, see [Maintenance hold](#maintenance-hold).|


Additional endpoints are:
| URI Path   | Function       |
|-----------|-----------------|
| / | Control page for web browsers. |
| /api | Status information in JSON format. |
| /systeminfo | Models, serial numbers, versions and names in JSON format, see [System information](#system-information). |
| /raw | Raw output from the primary information modbus message sent from the panel to the IOT module, evap unit status and diagnostic values. |
| /capture | Modbus messages recorded with capture=on. |
| /errors | Modbus message and error counts for each port, see [Error counters](#error-counters). |
| /modbus | Page to view the error counters, and start, stop and view the message capture in a web browser. |
| /wifi | WiFi Configuration Setup Page |
| /network | Network information in JSON format: WiFi IP address, signal and MAC address. Ethernet modules also show ETH_IP and ETH_MAC, the IP address is 0.0.0.0 when no cable is connected. |
| /wifiupdate | Used by the wifi page to save WiFi settings to the device. |
| /clearsavedwifi | This will clear the saved WiFi settings and restore the default broadcasting AP. |
| /restart | Restarts the module. |

## Raw output
The evap unit values are read from the control panel's own messages to the evap unit as they pass through, the module does not send any requests of its own.
Values are only included once they have been seen. See the [register map](Modbus.md#0x02---evap-unit) for more detail.

| Value | Description |
|-----------|-----------------|
| eb1008e600_cp1data | Primary information message from the panel to the IOT module, as decimal bytes. |
| panel_port | Serial port in use for the control panel, 0 = not detected yet. |
| panel_port_setting | Value set with panelport, 0 = auto. |
| panel_port_detected | Port detected from the panel's messages. |
| unit_normal_command | Register 0x0031, the last command accepted by the evap unit. Updates about every 7 seconds. |
| unit_operating_state | Register 0x0035, what the evap unit is doing. Updates about every 10 seconds. |
| unit_normal_command_age_ms<br>unit_operating_state_age_ms | Time since the value was last updated. |
| unit_status_raw | Registers 0x0018 to 0x0037 as hex. Updates about every 33 seconds, so can be older than the two values above. |
| unit_status_seq | Number of times unit_status_raw has been updated. |
| unit_status_age_ms | Time since unit_status_raw was last updated. |
| maintenance_hold | true while a hold is active. |
| maintenance_hold_remaining | Seconds until the hold ends. Only while a hold is active. |
| maintenance_hold_count | Number of panel commands changed by the hold. Only while a hold is active. |

unit_normal_command and unit_operating_state are decimal, convert to hex to read them.
Example with the cooler running at speed 6:

| Value | Decimal | Hex | Meaning |
|-----------|-----------|-----------|-----------------|
| unit_normal_command | 12386 | 30 62 | Speed 6, cooler mode |
| unit_operating_state | 5654 | 16 16 | Running at speed 6, pump and fan on |

## Message capture
An alternative to UDP logging, for networks where the module cannot connect to a logging host.
The Modbus Capture page at /modbus shows the messages live in a web browser, and can save them as a text file.

To use it from a script, send capture=on, then read /capture. The most recent 64 messages are kept, which is only a few seconds of traffic.
Use /capture?since=x to only get messages from number x onwards. If total is lower than x the capture has been restarted.

```json
{"enabled":true,"total":2,"frames":[
{"seq":0,"t":4813,"s":1,"hex":"EB030B0C000D50E2"},
{"seq":1,"t":4822,"s":1,"hex":"0203003500019437"}
]}
```

| Value | Description |
|-----------|-----------------|
| total | Messages recorded since capture=on. |
| seq | Message number, use this to skip messages already read. |
| t | Milliseconds since the module started. |
| s | Port the message arrived on, 1 or 2. 0 = sent by this module. |
| hex | Full message including CRC. |

Captures can include the WiFi network name, MAC address and equipment serial numbers. Check them before sharing.
A WiFi password set at the panel is replaced with zeros, except in monitor mode.

## Error counters
Used to find RS485 modules or wiring that drop or corrupt messages. Counting is always on and starts from zero when the module restarts.
The counters are shown on the Modbus Capture page at /modbus, or read them from /errors.

| Value | Description |
|-----------|-----------------|
| uptime | Time since the module started, and the counters were cleared. |
| counting | false while serial=on. Printing the messages slows the relay enough to cause errors, so they are not counted. |
| panel_port | Serial port in use for the control panel, the other port is the unit side. 0 = not detected yet. |
| port1_messages<br>port2_messages | Valid messages received on the port. |
| port1_errors<br>port2_errors | Times data was received but discarded, as it did not make a valid message. Several damaged messages close together count as one. |
| port1_error_percent<br>port2_error_percent | Errors as a percentage of messages and errors. |
| port1_stray<br>port2_stray | 1 to 3 bytes received on their own, too short to be a message. Not included in the errors. |
| unit_requests | Panel requests to the evap and heater units, once the unit has been detected. |
| unit_no_reply<br>unit_no_reply_percent | Requests where no valid reply arrived before the panel's next message. |

- Errors on one port point to the RS485 module or wiring on that port. If both are high check the power supply and ground.
- unit_no_reply without errors on either port can mean the unit side module is not sending correctly, or the unit is turned off.
- A message that is lost completely is only noticed as a missing reply. A module that does not send correctly to the panel is not detected.
- A few errors are normal. The page highlights 2% or more after 100 messages, this is a starting point and has not been measured against known faulty modules.

## Panel direction
The control panel can be wired to either serial port. The module detects which one from the panel's messages to the WiFi module, so this normally does not need to be set.
Use panelport=1 or panelport=2 to set it manually, or panelport=auto to go back to detection.

Panel messages for the WiFi module are answered on the same port they arrive on, and are not passed on to the unit side. All other messages (evap, heater, zones, second panel) are passed through.
If the direction is set incorrectly the panel will still work, but WiFi module messages are passed on to the unit side and a hold will have no effect.
Nothing is blocked or changed while monitor mode is on.

## Maintenance hold
Runs the evap unit at a set speed regardless of the panel, for testing and maintenance. Make sure nobody is working on the unit.

| Command | Action |
|-----------|-----------------|
| hold=4 | Fan speed 4 (0-10) |
| hold=2,pump | Fan speed 2 with the pump on. **Not tested** |
| hold=0,drain | Fan off with the drain open. **Not tested** |
| hold=off | End the hold |

- Works by changing the value in the panel's own command to the evap unit, no extra messages are sent. The panel repeats this command about every 7 seconds, so a hold can take that long to start or end.
- Works while the system is off at the panel. The panel display does not change during a hold.
- Ends after 5 minutes or if the module restarts. Sending another hold restarts the 5 minutes.
- Not available while the heater is in use, in monitor mode, or before the panel port is detected (returns error 409).

## Test scripts
PowerShell scripts in the Tools folder run the system through a series of steps and log the results. All need the system to be off to start.
If a login password is set, add -Password to the command.

| Script | Description |
|-----------|-----------------|
| Test-CoolerStatus.ps1 | Fan and cooler at several speeds, about 15 minutes. |
| Test-Hold.ps1 | Maintenance hold, about 6 minutes. |
| Test-PanelSync.ps1 | Checks acknowledgements, and that the module stays in sync after restarting it and the control panel, about 10 minutes. |
| Test-Settings.ps1 | Asks you to change settings at the panel and finds which registers hold them, about 2 minutes for each setting. |
| Test-PanelInfo.ps1 | Asks what the control panel's info screen shows for the pump and drain, and compares it with the flags in register `00 35`. You operate the panel. Uses water and drains the tank, about 10 minutes. |
| Test-PanelTemp.ps1 | Asks you to warm the control panel with a small heater, and checks if register `08 E7` is its temperature sensor, about 11 minutes. |
| Test-PanelWifi.ps1 | Asks you to set the WiFi from the control panel with a wrong password, disconnect, use the correct password, then restart it, and checks the messages, monitor mode and saved settings. Changes the module's WiFi network. Use -Original to record the same steps with the original module, that log will contain the WiFi password. About 15 minutes. |

Capture-WifiSetup.ps1 is not a test. It turns on monitor mode and records all messages while the original WiFi module is set up, with notes you type along the way. The log can contain the WiFi password.
It leaves monitor mode on, use monitor=off once the original module is disconnected. On firmware from before WiFi setup from the panel was added restart the module instead, as monitor=off could send an old command to the panel.

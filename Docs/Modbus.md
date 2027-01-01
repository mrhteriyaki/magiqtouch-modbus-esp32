[Back to Readme](../README.md)

## MODBUS:
The [Modbus Codes.ods](../Modbus%20Codes.ods) file contains information about the modbus messages used on the network.
Messages are sent in pairs with a request and response message.
The document formats these by the Slave ID, Function Code, Request, Response with notes about the information found in these message pairs.

All devices are on the same single network, the primary / zone 1 control panel is the authorative device that sends the requests, all other devices respond.
Data that is requested from the control panel is typically sent with function 0x03 (read request) and information sent (write request) is with 0x10.

Known Slave IDs:
|Slave ID| Related Purpose|
|-----------------|----------------|
|0x01 | Unknown|
|0x02 | Evap Unit|
|0x8C (140)| Unknown|
|0x8D (141)| Heater Unit|
|0x97 (151)| Control Panel 2|
|0xA5 (165)| Unknown|
|0xD4 (212)| Zone Controller by elimination � may also be shared heater|
|0xEB (235)| IOT WiFi Module|
|0xF4 (244)| Unknown|
|0xFA (250)| Unknown|
|0xFE (254)| Unknown|

## Reading a message
The **Slave ID** is the device a message is for. The **register** is the value inside that device being read or written.

Example, fan speed 6 with cooler on: `02 10 00 31 00 01 02 30 62`

| Bytes | Meaning |
|---|---|
| `02` | Slave ID (Evap Unit) |
| `10` | Function code (write) |
| `00 31` | First register |
| `00 01` | Register count |
| `02` | Byte count of the data that follows |
| `30 62` | Data |

Each register holds 2 bytes, so byte count = register count x 2.
The [Modbus Codes.ods](../Modbus%20Codes.ods) file has the register, register count and byte count in their own columns, the request data column only has what follows them.
Read requests (function 03) do not send a byte count, the value shown is the size expected in the reply.

To find the register for a byte in a block: first register + (byte offset / 2), counting from 0 at the first data byte.
Example: byte 50 of the block starting at `00 18` is register `00 31` (0x18 + 25).

## Register Map
Built from the recorded messages in [Modbus Codes.ods](../Modbus%20Codes.ods).
- **High** / **Low** is the first / second byte of the register.
- **Observed** = value was seen to match the behaviour, or is used by the ESP32 module code.
- **Unconfirmed** = a guess, or worked out from the data without being tested.
- Registers that are not listed have been seen in messages without a known meaning.

### 0x02 - Evap Unit
| Register | Access | Description | Status |
|---|---|---|---|
| `00 00` - `00 11` | Read | Unit information block (18 registers) | Observed |
| `00 02` - `00 04` | Read | Model, byte pairs reversed (EZQ 155) | Observed |
| `00 06` Low - `00 07` | Read | Serial number | Observed |
| `00 09` Low - `00 0A` | Read | Software version (`03 10 6D` = 200813 = 20R0813) | Observed |
| `00 18` - `00 37` | Read | Status block (32 registers), includes the registers below | Observed |
| `00 1A` | Read | Increases over time (14, 15, 16), possible counter | Unconfirmed |
| `00 1B` | Read | Increases over time (46, 50, 57), possible counter | Unconfirmed |
| `00 1C` | Read | Fan start counter, +1 each time the fan starts | Observed |
| `00 1D` | Read | Increases over time, no change in 14 minutes of running. Possible run hours. Also read on its own | Unconfirmed |
| `00 20` | Read | Likely a drain counter (248, 551). +1 for a manual drain and for the Tank Drain Delay, but not when it drained after a panel restart | Unconfirmed |
| `00 31` | Read / Write | Fan and cooler command. High = `30`, `31` while the cooler's quiet mode is on. Low = fan speed x 10 (hex), +1 open drain, +2 pump, +4 cooler auto (by temperature). See the examples below | Observed |
| `00 35` High | Read | `10` + actual fan speed, `10` when stopped. Can start at speed 5 before settling to a lower speed, this matches the Weather Seal Open Speed setting (5) | Observed |
| `00 35` Low | Read | Status flags, see below | |
| `00 36` High | Read | Likely the water salinity probe, not in uS/cm. Rises while water is in use, keeps a value when off, drops to 0 as the tank empties. Reads lower while the fan is running | Unconfirmed |
| `00 36` Low | Read | Varies while the fan is running after the tank has been filled, otherwise 0 | Unconfirmed |
| `00 37` Low | Read | Varies while the fan is running after the tank has been filled, otherwise 0 | Unconfirmed |

Flags in `00 35` Low:

| Flag | Description | Status |
|---|---|---|
| `01` | Drain valve open. Stays on after draining until the cooler starts, the same as the message on the panel. Turns on with a manual drain, after the Tank Drain Delay and after a panel restart. `00 36` High reaches 0 about 1.5 minutes later. `80` in the evap mode (`08 E8` Low) changes at the same time | Observed |
| `02` | Pump running, turns on 40 to 50 seconds after cooler mode starts, or within a few seconds if the tank already has water | Observed |
| `04` | Fan running | Observed |
| `10` | Possibly water level or inlet. Turns on about 10 seconds after cooler mode starts, stays on during a pad flush, off about a minute after the cooler or pump is turned off | Unconfirmed |

Examples of the `00 31` command sent by the panel:

| Command | Meaning |
|---|---|
| `30 00` | Off |
| `30 20` | External fan, speed 2 |
| `30 62` | Cooler manual, speed 6 |
| `30 36` | Cooler auto, speed 3 |
| `30 02` | Pad flush, pump on without the fan |
| `30 01` | Manual drain. Sent for about 40 seconds, then `30 00`. The valve stays open until the cooler starts |

Messages from the control panel to the evap unit, timing is about the same with the system on or off:

| Message | Description | About every |
|---|---|---|
| `02 10 00 31 00 01 02 30 XX` | Write command | 7 seconds |
| `02 03 00 35 00 01` | Read operating state | 10 seconds |
| `02 03 00 1D 00 01` | Read register `00 1D` | 29 seconds |
| `02 03 00 18 00 20` | Read status block | 33 seconds |

### 0x8C - Heater or Zone Control
| Register | Access | Description | Status |
|---|---|---|---|
| `00 6F` - `00 79` | Read | Unknown block (11 registers), last byte changes | Unconfirmed |

### 0x8D - Heater Unit
| Register | Access | Description | Status |
|---|---|---|---|
| `00 63` Low | Write | `00` system off, `80` system on without the heater, `C1` to `CA` recycle fan mode at speed 1 to 10. Also sent while a heater maximum fan speed is being changed, see below | Observed |
| `00 64` | Read / Write | `08 A0` in all recordings. `A` may be the heater Max System Fan Speed (10) | Unconfirmed |
| `00 64` - `00 9E` | Read | Heater information block (59 registers requested): type, model, serial, versions | Observed |
| `00 6E` | Write | Possible heater heartbeat | Unconfirmed |
| `00 94` - `00 9A` | Read | Diagnostic information, running history / fault log | Observed |
| `00 9B` - `00 9C` | Write | Likely the same clock sent to Control Panel 2 at `00 C7` (`00 9C` has the matching value `2C F2`) | Unconfirmed |

#### Fan runs while changing the maximum fan speed
Changing a zone's heater maximum fan speed in the panel settings can run the heater fan, even with the system off. The panel starts and stops it, it is not a command from the WiFi module (the command number at `0B 0C` does not change).

While the zone 1 setting is open:
- The panel reports recycle fan mode (`08 F6` = `03`) and system power on (`08 E5` lowest bit), so the ESP32 module and Home Assistant can briefly show the system as on.
- The panel writes the fan speed to `00 63` (`C7` = speed 7), it follows the setting as it is changed.
- The fan is stopped by the panel afterwards. No heating was seen.

Changing the zone 2 setting also sent a fan command (`CA`) for about 5 seconds, but power stayed off and the fan was not heard. Unconfirmed if the fan runs for zone 2.

### 0x97 - Control Panel 2
| Register | Access | Description | Status |
|---|---|---|---|
| `00 C7` | Write | Time, seconds | Observed |
| `00 C8` | Write | Time, multiplier (x 65535 seconds) | Observed |
| `00 C9` High | Write | `30`, +`80` while the system is on, +`04` while the cooler or a pad flush is running | Observed |
| `00 C9` Low | Write | `52` fan mode, `10` cooler manual, `00` cooler auto, `60` pad flush. Mode values are kept when off | Unconfirmed |
| `00 CA` | Write | Unknown, `00 00` or `64 00` | Unconfirmed |
| `00 CB` | Write | Unknown, `80 00` in all recordings | Unconfirmed |
| `00 CD` Low | Write | Zone 1 fan speed (1 to 10), or the temperature target in cooler auto. The whole register is `FF FF` during a pad flush. Matches the speed set while running. Also follows the zone 1 heater maximum fan speed while it is being changed. Keeps a value with the system off | Observed |
| `00 CE` Low | Read / Write | High digit = zone 2 heater maximum fan speed, `8A` = 8, `5A` = 5. Low digit is `A` in all recordings, may be the heater Max System Fan Speed (10). It is not Set Fan Speed, which was changed without any register following it | Observed |
| `00 CE` High | Read | `00`, changed to `20` after the zone 2 maximum fan speed was changed | Unconfirmed |
| `00 E5` High | Read | Zone 2 temperature | Observed |
| `00 EF` Low | Write | Command number, matches the number sent by the IOT module | Observed |
| `00 F0` | Write | Unknown, `00 00` or `00 15` | Unconfirmed |

### 0xD4, 0xD5, 0xD6 - Heater or Zone Control
| Slave ID | Register | Access | Description | Status |
|---|---|---|---|---|
| D4 | `00 FA` | Write | Likely the zones in use, `00 01` while changing the zone 1 maximum fan speed, `00 02` for zone 2. `00 00` and `00 03` also seen | Unconfirmed |
| D4 | `00 FB` - `01 00` | Read | Unknown block (6 registers) | Unconfirmed |
| D5 | `00 FA` - `01 00` | Read | Unknown block (7 registers), seen after CP1 startup | Unconfirmed |
| D6 | `00 FA` | Write | `00 00` offline, `00 01` with control panel alone | Unconfirmed |
| D6 | `00 FA` - `01 00` | Read | Unknown block (7 registers), seen after CP1 startup | Unconfirmed |

### 0xEB - IOT WiFi Module
Information read from the module by Control Panel 1:

| Register | Access | Description | Status |
|---|---|---|---|
| `02 58` Low | Read | WiFi status, `21` disconnected, `01` connected, `00` connected. Likely `20` = no WiFi and `01` = not connected to the app service. `20` was also seen for a time after a panel restart | Observed |
| `02 59` - `02 69` | Read | Current WiFi network, see [WiFi setup](#wifi-setup) | Observed |
| `03 E4` - `03 E5` | Read | Module version | Observed |
| `03 E6` - `03 E8` | Read | MAC address, byte pairs reversed | Observed |
| `03 E9` | Read | `00 00`, only when the panel requests 6 registers from `03 E4`. The panel repeats this request about every 2 seconds until it is answered. After it is answered on a panel restart, the panel reads the 7 blocks used for [WiFi setup](#wifi-setup) (`02 59` to `03 83`), then `03 E4` again with 5 registers. The original module answers all of these. An earlier ESP32 version answered only the first and caused "System modification detected" on the next panel restart. The ESP32 module now answers all of them, and the panel restarts without the prompt | Observed |

#### WiFi setup
Recorded with the original module (version 01.09) while joining it to a network from the panel.

The ESP32 module answers these registers the same way, so its WiFi can be set from the panel.
- New details are only saved once connected. If it cannot connect within 25 seconds it goes back to the previous network, and reports disconnected for 2 minutes more so the panel does not take it as success. The original module stays disconnected.
- Networks without a password are not supported.
- The app account registers are always blank.
- During a [web login reset](NewModule.md#reset-the-web-login-from-the-control-panel) the first network in the list is `RESET WEB LOGIN`. Selecting it does not change the WiFi, the module reports that name as the current network for 30 seconds. Not tested on a panel yet.
- Disconnecting at the panel clears the saved network and restarts the ESP32, which then turns on its own setup network, the same as a new module.

| Register | Access | Description | Status |
|---|---|---|---|
| `02 59` - `02 69` | Read | Current network, a network entry. High byte of the last register is the length of the name | Observed |
| `02 6A` - `02 7A` | Write | Network selected at the panel, copied from the scan list entry | Observed |
| `02 7B` - `02 9B` | Write | WiFi password as plain text, byte pairs reversed | Observed |
| `02 7B` - `02 9B` | Read | Always blank, including after a password is set | Observed |
| `02 9C` | Write | First network to list. `00 00` for the first page, which also starts a scan, `00 04` for the next | Observed |
| `02 9D` | Read | Number of networks found, on all pages | Observed |
| `02 9E` - `02 E1` | Read | Scan list, 4 network entries for the current page, starting at `02 9E`, `02 AF`, `02 C0`, `02 D1`. High byte of the last register in each is likely the signal strength, `D7` = -41 dBm | Observed |
| `02 E2` - `03 14` | Read | App account email address, byte pairs reversed | Observed |
| `03 15` - `03 47` | Read | Blank, likely the app account password | Unconfirmed |
| `03 48` - `03 61` | Read | Unknown, blank | Unconfirmed |
| `03 62` - `03 82` | Read | Unknown, blank | Unconfirmed |
| `03 83` - `03 A2` | Read | Unknown, blank | Unconfirmed |

A network entry is 17 registers: the name in 16 registers (32 characters, byte pairs reversed), then one register with a different use in each list.

**Disconnect From Wi-Fi** on the panel writes a blank name to `02 6A`, then a blank password to `02 7B`. Only the first character may be cleared, with the rest of an earlier name still after it. The original module then reports status `21` and a blank network name, and keeps the account email.

With a wrong password the original module stays at status `21` with the new network name, and the panel shows that it could not connect.

Order of messages:
1. Opening the WiFi setup screen reads 7 blocks: `02 59`, `02 7B`, `02 E2`, `03 15`, `03 48`, `03 62`, `03 83`.
2. The panel writes `02 9C`, then reads the scan list about 8 seconds later in two parts, `02 9D` (35 registers) and `02 C0` (34 registers).
3. The panel writes the selected network to `02 6A`, then the password to `02 7B` about 3 seconds later. No other write follows, so the password likely starts the connection.
4. The panel keeps reading `02 58` about every 5 seconds. The name changed at the first read after the password, and the status changed from `21` to `01` at the next, about 6 seconds after the password.

The app login was not recorded. Recordings of the setup contain the WiFi password and account email, remove them before sharing.

Commands read from the module by Control Panel 1 (`0B 0C` - `0B 18`). X numbers match the names used in the spreadsheet and ESP32 code:

| Register | Name | Description | Status |
|---|---|---|---|
| `0B 0C` | X1, X2 | Command number, +1 for each command | Observed |
| `0B 0D` High | X3 | WiFi signal strength (-dB), the original module sends `00` now and then | Observed |
| `0B 0D` Low | X4 | System power, `10` on, `11` off | Observed |
| `0B 0E` High | X5 | Cooler mode, `42` off, `02` on by fan speed, `22` on by temperature | Observed |
| `0B 0E` Low | X6 | Evap fan speed, `41` + (speed x 2). Combined with X5 in temperature mode | Observed |
| `0B 0F` | X7, X8 | Heater settings | Observed |
| `0B 10` Low | X10 | Temperature target x 2 | Observed |
| `0B 11` Low | X12 | Temperature target x 2 | Observed |
| `0B 12` Low | X14 | Zone control, +1 zone 1, +2 zone 2 | Observed |
| `0B 13` High | X15 | Possible zone 4 | Unconfirmed |
| `0B 13` Low | X16 | Possible zone 3 | Unconfirmed |
| `0B 14` High | X17 | Zone 2 temperature target (heater) | Observed |
| `0B 14` Low | X18 | Zone 1 temperature target | Observed |

Information written to the module by Control Panel 1:

| Register | Access | Description | Status |
|---|---|---|---|
| `05 DA` - `05 E3` | Write | Zone 1 name, up to 20 characters, byte pairs reversed | Observed |
| `05 E5` - `05 EE` | Write | Zone 2 name, same format | Observed |
| `05 F0` - `06 46` | Write | Zone 3 to 10 names, same format. Start at `05 F0`, `05 FB`, `06 06`, `06 11`, `06 1C`, `06 27`, `06 32`, `06 3D` | Observed |
| `05 E4`, `05 EF`, ... `06 47` | Write | Register between each name, has the first 2 characters of the next name | Unconfirmed |
| `06 48` - `06 4B` | Write | Unknown | Unconfirmed |
| `06 4C` - `06 83` | Write | Cooler information, 4 coolers of 14 registers each, see below | Observed |
| `06 84` - `06 AD` | Write | Likely coolers 5 to 7, all `00` in recordings | Unconfirmed |
| `06 AE` - `06 D7` | Write | Likely coolers 8 to 10, all `00` in recordings | Unconfirmed |
| `06 D8` - `06 F0` | Write | Heater information and settings, see below | |
| `06 F1` - `06 F4` | Write | Panel software version as text (44R0719), only seen when the panel starts | Unconfirmed |
| `08 E5` | Write | Lowest bit = system power. Value increases by `10` for each change made at the panel | Observed |

Cooler information, registers for the first cooler. Add 14 for each of the next coolers. The cooler was briefly in the second position after a panel restart.

| Register | Description | Status |
|---|---|---|
| `06 4C` - `06 4D` | Serial number, same number as the panel's About Appliance screen | Observed |
| `06 4E` - `06 54` | Model text (EZQ 155), not reversed | Observed |
| `06 55` | Unknown, `00 02` | Unconfirmed |
| `06 56` - `06 57` | Software version, `00 03 10 6D` = 200813 = 20R0813 | Observed |

Heater information and settings:

| Register | Description | Status |
|---|---|---|
| `06 D8` Low | Unknown, changes (`34`, `50`, `54`) | Unconfirmed |
| `06 DA`, `06 ED`, `06 EF` | Cooler minimum (High) and maximum (Low) set temperature, `12 1C` = 18 and 28. All three change together | Observed |
| `06 DB` | `00 A0`, `01 A0` just after a panel restart | Unconfirmed |
| `06 DC` - `06 E3` | Model text (TQ430N) | Observed |
| `06 E4` - `06 E5` | Heater serial number | Observed |
| `06 E6` | `00 8D`, the heater's slave ID | Unconfirmed |
| `06 E7` | Heater software version, `81 09` = V1.09 | Observed |
| `06 E8` | Same value as heater register `00 9A` | Observed |
| `06 EA` | Heater minimum (High) and maximum (Low) set temperature, `00 25` = 0 and 37 | Observed |
| `06 EB`, `06 EC`, `06 EE`, `06 F0` | Unknown, `03 8A`, `00 01`, `00 F4`, `00 12` | Unconfirmed |

[Test-Settings.ps1](../Tools/Test-Settings.ps1) can be used to identify the settings.

Settings that did not change any register when saved with the system off, so are likely kept in the panel: automatic clean hours, heater Set Fan Speed and heater quiet mode.

System status written to the module by Control Panel 1 (`08 E6` - `09 17`, older panel software sends up to `09 19`). X numbers are the byte position in the whole message, starting from 0:

| Register | Name | Description | Status |
|---|---|---|---|
| `08 E7` | x9, x10 | Control Panel 1 temperature sensor x 10, `00 C4` = 19.6. Updates in every mode, including off. Confirmed by warming the panel with [Test-PanelTemp.ps1](../Tools/Test-PanelTemp.ps1) | Observed |
| `08 E8` High | x11 | `01` during automatic cleaning and also during a pad flush | Observed |
| `08 E8` Low | x12 | Evap mode (low digit): `1` cooler manual off, `3` cooler auto off, `4` pad flush, `5` cooler manual, `7` cooler auto, `9` external fan, `0` heater. Keeps the last mode when off, matches Last Running State on the panel. High digit bit `80`, see the evap unit `01` flag. Bit `10` is on while the cooler's quiet mode is on, also with the system off | Observed |
| `08 E9` | x13, x14 | Last digit is the evap fan speed set by the panel, actual speed is evap unit `00 35`. In cooler auto the digits before it are the temperature target, `01 23` = target 18 (`12`), speed 3 | Observed |
| `08 EC` - `08 F2` | x19 - x32 | Copy of evap unit registers `00 36`, `00 18` to `00 1D` | Observed |
| `08 F6` Low | x40 | Heater mode, `01` heater, `03` recycle fan | Observed |
| `08 F7` Low | x42 | Heater fan speed (low digit) | Observed |
| `08 F8` Low | x44 | Temperature target, cooler and heater (zone 1) | Observed |
| `08 F9` Low | x46 | Thermistor temperature | Observed |
| `09 06` Low | x72 | Temperature target x 4, `48` = 18, `4C` = 19 | Observed |
| `09 07` Low | x74 | Temperature target x 4, same as `09 06` | Observed |
| `09 0A` Low | x80 | Zones enabled, lowest bit zone 1, second bit zone 2 | Observed |
| `09 0B` Low | x82 | Possibly the zone in use, `01` while changing the zone 1 maximum fan speed, `02` for zone 2 | Unconfirmed |
| `09 0E` High | x87 | Zone 1 temperature, only updates while using a temperature target and keeps the last value after. `9D` (157) = no reading yet. Use `08 E7` instead | Observed |
| `09 0E` Low | x88 | Zone 1 temperature target | Observed |
| `09 0F` High | x89 | Zone 2 temperature sensor | Unconfirmed |
| `09 0F` Low | x90 | Zone 2 temperature target | Observed |

### Other devices
| Slave ID | Register | Access | Description | Status |
|---|---|---|---|---|
| 01 | `00 00` - `00 11` | Read | Unknown, same request as the Evap Unit information block | Unconfirmed |
| A5 | `01 2C` - `01 33` | Read | Unknown | Unconfirmed |
| F4 | `00 05` | Read | Only seen during system installation | Unconfirmed |
| FA | `01 C1` - `01 C7` | Read | Seen after CP1 startup | Unconfirmed |
| FE | `03 1F` | Write | Temperature target x 10, `00 B4` = 18.0 | Observed |
| FE | `03 21` | Write | Control Panel 1 temperature sensor x 10, same as `08 E7` sent to the WiFi module | Observed |

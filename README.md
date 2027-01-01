# MagIQTouch Modbus

An ESP32 WiFi interface for Seeley MagIQtouch evaporative coolers and gas heaters, including Breezair and Braemar units.  
This project is an alternative to the official WiFi Module, providing local access and control with a built-in [control page](#local-control-page), a simple [REST API](Docs/Api.md) and a [Home Assistant integration](https://github.com/mrhteriyaki/magiqtouch-modbus-esp32-ha).

## Getting Started
1. Check the [tested configuration and limitations](Docs/Tested.md) for your system.
2. Get the parts from the [hardware list](Docs/HardwareList.md).
3. Install the firmware and connect to WiFi with the [configuration steps](Docs/Configuration.md).
4. Connect the module using the [wiring diagram](#wiring-diagram).
5. [Add the module to your system](Docs/NewModule.md) (not required if you are replacing the official WiFi module).
6. Optional: Install the [Home Assistant integration](https://github.com/mrhteriyaki/magiqtouch-modbus-esp32-ha).

## Local Control Page
Browse to http://esp32-aircon.local/ (or the module's IP address) to control the system from a phone or computer, without Home Assistant or an internet connection.

<img src="Images/control-page.png" alt="Control page with mode buttons, zone temperatures and links" width="400">

- **Mode:** Off, Heat, Cool (Manual), Cool (Auto), Fan (External) and Fan (Recycle).
- **Fan speed:** 1 to 10, for the fan modes and Cool (Manual).
- **Target temperature:** 0 to 28°C, for Heat and Cool (Auto). Zone 2 has its own target in Heat.
- **Zones:** Turn each heater zone on or off in Heat. Zone names set on the control panel are used.

Changes are shown as "Waiting for the panel..." until the control panel confirms them, normally about 2 seconds.

Modes for units that are not detected are hidden, use "Show all modes" if a unit is not detected correctly.  
If your system does not have zoning, set "Heater zones on this system" to 1.

The page also has links to the WiFi setup, network information, [Modbus capture](Docs/Api.md#message-capture), [system information](Docs/Api.md#system-information), and to restart the module.

### Login
The page and API can be used by anyone on the network until a password is set, under Login Password on the control page. See [Login](Docs/Api.md#login) for using the API with a password.

- After 5 wrong passwords an IP address is banned for 10 minutes.
- If you forget the password, use **Forgot password?** on the login page, then [select RESET WEB LOGIN on the control panel](Docs/NewModule.md#reset-the-web-login-from-the-control-panel).
- The connection is not encrypted (HTTP), so still only connect the module to a network you trust.
- If updates over WiFi are turned on (`OTA_ENABLED` in NetworkSettings.h) they use their own password, change `OTA_PASSWORD` from the default.

## Wiring Diagram
Wiring diagram for the device:  
(Note Ethernet boards use alternate pins)  

![diagram](Images/diagram.png)

### For ethernet boards:
For the WT32-ETH01, change `#define USING_WIRED_ETHERNET 0` to `1` in NetworkSettings.h before uploading. WiFi setup is optional when a network cable is connected.  
These pins are used:  

IO5  / RX2 -> RS485 Module 1 TX  
IO17 / TX2 -> RS485 Module 1 RX  
IO14 -> RS485 Module 2 TX  
IO15 -> RS485 Module 2 RX  


## RS485 to RJ45 Connector Wiring
The cables from the control panel and control board use a 6P6C male connector so that would be ideal.  
However I did not have one available in testing so for this will use a regular 8P8C Wall jack.

| RS485 Module | RJ45 Wire (A Wiring) |
|--------------|-----------|
| 5V (Control Panel Port Only) | Solid Green and Solid Orange |
| GND | Brown/White and Blue/White. |
| RS485 A | Solid Blue |
| RS485 B | Orange/White |

The standard 8P8C / RJ45 female ethernet wall jack can be used to connect to the cables to the device.  
The connector to the system board only requires A,B serial wires and ground.  
The connector to the control panel requires A,B, GND and 5V to power the panel.  

The 5v power should also be connected to the 5V Pin on the ESP32, to power both RS485 modules and one RJ45 ports for the control panel.  
The pinout on the rear of an RJ45 jack can vary with A/B positions, so make sure to match up the colours not positions in the image below. 

![RJ45](Images/rj45.PNG)


Once you have wired up your device prepared, you should be able to connect it inbetween the heater unit control board and primary control panel.

If you are not replacing an existing WiFi module, you should be prompted when the module is detected to setup the WiFi settings, tap latter on this prompt.  
Try the the component configuration update if it does not show up in Settings -> Service.
[Instructions for detecting components](Docs/NewModule.md)


Here is my mess wired up inside a 3d printed housing, STL files for 3d printing available in the Housing-CAD-STL folder.  
(Image reflects older wiring with 9/10 pins, has been moved to use alternate pins since photo was taken.)  

![insidebox](Images/inside_box.jpg)

Mounted inside the return air wallspace:  
![mounted](Images/mounted.jpg)


## More Technical Notes:

### Control Panel Wiring / Pin Information: [Link](Docs/ControllerWiring.md)

### MODBUS Information [Link](Docs/Modbus.md)





[Back to Readme](../README.md)

## New Module Setup.
These are the steps to add the module to your system.
If you use the official WiFi IOT module these steps are not required as it should already be configured for your system.
Swapping from the official module to this ESP Module does not require reconfiguration.

1. Go to Settings -> General -> System Configuration (Bottom of the list)
If you are prompted for a code, try **7378** (this is the code printed in my manual, if it doesnt work check your manual as it has the service code).

![syscfg1](../Images/setup/syscfg1.jpg)

2. Display or Modify existing System.
   
![syscfg2](../Images/setup/syscfg2.jpg)

3. Tap accept to start the system modbus scan.

![syscfg3](../Images/setup/syscfg3.jpg)

4. It will scan for a couple minutes.

![syscfg4](../Images/setup/syscfg4.jpg)

5. When complete should display a summary of components on the system.

![syscfg5](../Images/setup/syscfg5.jpg)

6. The module should be detected as WiFi Smart Control, tap accept to complete the setup and the controller will restart.

![syscfg6](../Images/setup/syscfg6.jpg)

7. Once the device startup is complete, it should be ready to go.

## WiFi setup from the control panel
The module's WiFi network can be changed from the panel's MagIQtouch Smart App Setup screen, under WiFi Connection.
Select the network and enter the password. The settings are only saved if the module can connect, otherwise it goes back to the previous network.
Disconnect From Wi-Fi clears the saved network and restarts the module, which then broadcasts its own 'ESP32-AIRCON' setup network again.
The App Account option is for the official app and is not used.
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
The module's WiFi network can be changed from the panel:
1. Select **Settings**.
2. On the General tab, select **Wi-Fi Smart App Setup** and wait for it to load.
3. Select **Wi-Fi Connection**, it shows the current network.
4. Select **Modify Wi-Fi Connection**.
5. Select the network and enter the password.

The settings are only saved if the module can connect, otherwise it goes back to the previous network.
Disconnect From Wi-Fi clears the saved network and restarts the module, which then broadcasts its own 'ESP32-AIRCON' setup network again.
The App Account option is for the official app and is not used.

## Reset the web login from the control panel
Removes a forgotten web login password. WiFi and other settings are not changed.

1. Browse to the module, select **Forgot password?** on the login page, then **Start reset**. This also works while your IP address is banned. You then have 10 minutes.
2. On the panel, select **Settings**.
3. On the General tab, select **Wi-Fi Smart App Setup** and wait for it to load.
4. Select **Wi-Fi Connection**.
5. Select **Modify Wi-Fi Connection**. Do not select Disconnect From Wi-Fi, it clears the saved network.
6. Select **RESET WEB LOGIN** from the list of networks. It is only listed during the 10 minutes, if it is missing go back and open the list again.
7. Enter any 8 characters as the password, such as 12345678. It is not used, so do not enter a real password.
8. The login page shows when the password has been removed, and has a link to set a new one.

The panel should show RESET WEB LOGIN as the connected network for about 30 seconds, then your own network again. The module stays connected to your network the whole time.
If the 10 minutes ran out the panel shows that it could not connect, and the password is not changed.

The reset is not available in monitor mode. Turn the module's power off and on to end monitor mode.

[Back to Readme](../README.md)

# Configuration Steps

## Install the firmware
1. Download and install [Arduino IDE](https://www.arduino.cc/en/software/).
2. Download the contents of the folder [ArduinoControlLAN-AirconControl](../ArduinoControlLAN-AirconControl) and open the file ArduinoControlLAN-AirconControl.ino, the Arduino IDE should open.
3. Under Tools > Board > Boards Manager, install the package "esp32 by Espressif Systems".
4. Select Tools > Port and select the port related to the ESP32 module.
5. Click the Upload button (right pointing arrow).
6. Once the upload is completed, restart the device to ensure it resets after the upload.

## Connect to WiFi
7. The device will then broadcast a local WiFi network named 'ESP32-AIRCON', connect to it with passkey 'ExtraTasty123!'
8. Browse to http://esp32-aircon.local/wifi (or http://192.168.4.1/wifi)
9. Enter your normal WiFi network name/password and click save.  
The device will then reboot and join the WiFi network with the provided details.  
(If you enter incorrect WiFi details, you will need to re-flash with the 'erase all flash' option enabled to clear the saved settings.)
10. Confirm the device is accessible by browsing to http://esp32-aircon.local/  
The [control page](../README.md#local-control-page) is displayed. Status information in JSON format is available from http://esp32-aircon.local/api, similar to [this example](Api.md).

Once connected to the control panel, the WiFi network can also be [set from the panel](NewModule.md#wifi-setup-from-the-control-panel).

## Next steps
- [Wire up the module](../README.md#wiring-diagram)
- [Add the module to your system](NewModule.md) (not required if you are replacing the official WiFi module)

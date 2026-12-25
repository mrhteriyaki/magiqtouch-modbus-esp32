#pragma once
#include "PanelWiFi.h"

// Scans and joins networks for the WiFi setup on the control panel.
// Separate from NetworkSettings so those files can be customised, uses the settings saved by LanController.
class PanelWiFiNetwork {
public:
  static void Setup();  // Before the modbus task is started.

  // These do not wait, so are safe to use from the modbus task.
  static void Scan();
  static void Join(const char *ssid, const char *password);  // Blank ssid = current network.
  static void Disconnect();
  static void GetState(PanelWiFiState &state);

private:
  static void Task(void *parameter);
  static void ScanNetworks();
  static void JoinNetwork(const char *newSsid, const char *password);
  static void DisconnectNetwork();
  static void SetSsid(const char *ssid);
};

#pragma once
#include <WebServer.h>
#include "PanelWiFi.h"

// Optional password for the web pages and API, off until a password is set on /password.
// Browsers use the login page and a cookie, other clients send the password with basic authentication (any username).
// A forgotten password is removed by selecting PANELWIFI_RESETNAME in the WiFi list on the control panel.
class WebLogin {
public:
  // Web server task only.
  static void Setup(WebServer &webServer);
  static void On(const char *path, HTTPMethod method, void (*handler)());  // Adds a page that needs the login.
  static void Update();

  // Modbus task only, these do not wait.
  static void PanelReset();                         // The reset entry was selected at the panel.
  static bool PanelResultShown();                   // True for a short time after PanelReset.
  static void UpdatePanelState(PanelWiFiState &state);

private:
  static bool Allow();
  static bool HasCookie();
  static bool CheckPassword(const String &password);
  static void HashPassword(const uint8_t *salt, const String &password, uint8_t *hash);
  static bool Save(const String &password);
  static bool Remove();
  static void SendCookie();
  static void SendRefused();

  static void LoginPage();
  static void Login();
  static void Logout();
  static void Status();
  static void StartReset();
  static void PasswordPage();
  static void ChangePassword();
};

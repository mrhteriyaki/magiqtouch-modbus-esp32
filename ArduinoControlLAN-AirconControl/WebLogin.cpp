#include "WebLogin.h"
#include "LoginGuard.h"
#include "LoginPage.h"
#include <Preferences.h>
#include <esp_random.h>
#include <esp_timer.h>
#include <mbedtls/base64.h>
#include <mbedtls/sha256.h>

#define MINPASSWORD 8
#define MAXPASSWORD 64
#define COOKIESECONDS 2592000     // 30 days.
#define RESETWINDOW 600000        // Time to select the reset entry at the panel.
#define PANELRESULTTIME 30000     // Time the panel is shown the result of a reset.
#define PANELRESULTDELAY 4000     // Report disconnected first, the same as when joining a network.

extern volatile bool MonitorMode;
extern volatile uint8_t PanelPortDetected;

// Saved as one value, so a power loss while saving cannot leave half of a new password.
struct LoginRecord {
  uint8_t salt[16];
  uint8_t hash[32];
  uint8_t token[16];  // Value of the login cookie. Changes with the password, which logs out every browser.
};

// Web server task only.
static WebServer *server;
static LoginRecord login;
static bool loginEnabled = false;
static LoginGuard guard;
static int64_t resetStarted = 0;

// Shared with the modbus task.
static volatile bool resetOpen = false;       // Written by the web server task.
static volatile bool resetRequested = false;  // Set by the modbus task, cleared by the web server task.

// Modbus task only.
static bool panelResultShown = false;
static bool panelResultAccepted = false;
static unsigned long panelResultTime = 0;

static int64_t Now() {
  return esp_timer_get_time() / 1000;
}

static uint32_t ClientAddress() {
  return (uint32_t)server->client().remoteIP();
}

static int SecondsLeft(int64_t ms) {
  return (ms > 0) ? (int)((ms + 999) / 1000) : 0;
}

// Takes the same time wherever the difference is.
static bool SameBytes(const uint8_t *a, const uint8_t *b, size_t length) {
  uint8_t difference = 0;
  for (size_t i = 0; i < length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}

static String TokenText() {
  char text[sizeof(login.token) * 2 + 1];
  for (size_t i = 0; i < sizeof(login.token); i++) {
    snprintf(text + i * 2, 3, "%02x", login.token[i]);
  }
  return String(text);
}

void WebLogin::Setup(WebServer &webServer) {
  server = &webServer;

  Preferences store;
  store.begin("login", false);
  loginEnabled = store.getBytesLength("record") == sizeof(login) && store.getBytes("record", &login, sizeof(login)) == sizeof(login);
  store.end();

  static const char *headers[] = { "Cookie", "Accept" };  // Authorization is always available.
  server->collectHeaders(headers, 2);

  server->on("/login", HTTP_GET, LoginPage);
  server->on("/login", HTTP_POST, Login);
  server->on("/login/status", HTTP_GET, Status);
  server->on("/login/reset", HTTP_POST, StartReset);
  server->on("/logout", HTTP_POST, Logout);
  On("/password", HTTP_GET, PasswordPage);
  On("/password", HTTP_POST, ChangePassword);
}

void WebLogin::On(const char *path, HTTPMethod method, void (*handler)()) {
  server->on(path, method, [handler]() {
    if (Allow()) {
      handler();
    }
  });
}

void WebLogin::Update() {
  if (resetRequested) {
    Serial.println(Remove() ? "Web login removed from the panel." : "Web login removed from the panel, but this could not be saved.");
    guard.Clear();
    resetOpen = false;
    resetRequested = false;
  } else if (resetOpen && Now() - resetStarted >= RESETWINDOW) {
    resetOpen = false;
  }
}

// Sends the response if the request is not allowed.
bool WebLogin::Allow() {
  if (!loginEnabled || HasCookie()) {
    return true;
  }

  String authorization = server->header("Authorization");
  if (authorization.startsWith("Basic ")) {
    String encoded = authorization.substring(6);
    encoded.trim();
    uint8_t decoded[256];
    size_t length = 0;
    String password;
    if (mbedtls_base64_decode(decoded, sizeof(decoded) - 1, &length, (const uint8_t *)encoded.c_str(), encoded.length()) == 0) {
      decoded[length] = 0;
      const char *separator = strchr((const char *)decoded, ':');
      if (separator != nullptr) {
        password = separator + 1;
      }
    }
    if (CheckPassword(password)) {
      return true;
    }
  }
  SendRefused();
  return false;
}

bool WebLogin::HasCookie() {
  String cookies = server->header("Cookie");
  String expected = TokenText();
  int start = 0;
  while (start < (int)cookies.length()) {
    int end = cookies.indexOf(';', start);
    if (end < 0) {
      end = cookies.length();
    }
    String cookie = cookies.substring(start, end);
    cookie.trim();
    if (cookie.startsWith("login=") && cookie.length() == 6 + expected.length()
        && SameBytes((const uint8_t *)cookie.c_str() + 6, (const uint8_t *)expected.c_str(), expected.length())) {
      return true;
    }
    start = end + 1;
  }
  return false;
}

// Always false while the address is banned, even if the password is correct.
bool WebLogin::CheckPassword(const String &password) {
  uint32_t address = ClientAddress();
  if (guard.BanRemaining(address, Now()) > 0) {
    return false;
  }
  uint8_t hash[sizeof(login.hash)];
  HashPassword(login.salt, password, hash);
  if (SameBytes(hash, login.hash, sizeof(hash))) {
    guard.Succeeded(address, Now());
    return true;
  }
  guard.Failed(address, Now());
  if (guard.BanRemaining(address, Now()) > 0) {
    Serial.println("Too many wrong passwords, banned " + server->client().remoteIP().toString());
  }
  return false;
}

void WebLogin::HashPassword(const uint8_t *salt, const String &password, uint8_t *hash) {
  mbedtls_sha256_context context;
  mbedtls_sha256_init(&context);
  mbedtls_sha256_starts(&context, 0);
  mbedtls_sha256_update(&context, salt, sizeof(login.salt));
  mbedtls_sha256_update(&context, (const uint8_t *)password.c_str(), password.length());
  mbedtls_sha256_finish(&context, hash);
  mbedtls_sha256_free(&context);
}

bool WebLogin::Save(const String &password) {
  LoginRecord record;
  esp_fill_random(record.salt, sizeof(record.salt));
  esp_fill_random(record.token, sizeof(record.token));
  HashPassword(record.salt, password, record.hash);

  Preferences store;
  store.begin("login", false);
  bool saved = store.putBytes("record", &record, sizeof(record)) == sizeof(record);
  store.end();
  if (saved) {
    login = record;
    loginEnabled = true;
  }
  return saved;
}

bool WebLogin::Remove() {
  Preferences store;
  store.begin("login", false);
  bool removed = !store.isKey("record") || store.remove("record");
  store.end();
  loginEnabled = false;
  return removed;
}

// SameSite stops other websites from using the login.
void WebLogin::SendCookie() {
  server->sendHeader("Set-Cookie", "login=" + TokenText() + "; Path=/; Max-Age=" + String(COOKIESECONDS) + "; HttpOnly; SameSite=Strict");
}

// The login page for a browser, or text for other clients.
// There is no WWW-Authenticate header, it would make browsers show their own prompt instead of the page.
void WebLogin::SendRefused() {
  int banSeconds = SecondsLeft(guard.BanRemaining(ClientAddress(), Now()));
  int code = (banSeconds > 0) ? 429 : 401;
  if (banSeconds > 0) {
    server->sendHeader("Retry-After", String(banSeconds));
  }
  server->sendHeader("Cache-Control", "no-store");
  if (server->method() == HTTP_GET && server->header("Accept").indexOf("text/html") >= 0) {
    server->send_P(code, "text/html", LOGIN_PAGE_HTML);
  } else if (banSeconds > 0) {
    server->send(code, "text/plain", "Too many wrong passwords, try again in " + String((banSeconds + 59) / 60) + " minutes.");
  } else {
    server->send(code, "text/plain", "Login required, or the password is wrong.");
  }
}

void WebLogin::LoginPage() {
  server->sendHeader("Cache-Control", "no-store");
  server->send_P(200, "text/html", LOGIN_PAGE_HTML);
}

void WebLogin::Login() {
  if (loginEnabled) {
    if (!CheckPassword(server->arg("password"))) {
      SendRefused();
      return;
    }
    SendCookie();
  }
  server->send(200, "text/plain", "OK");
}

void WebLogin::Logout() {
  server->sendHeader("Set-Cookie", "login=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict");
  server->send(200, "text/plain", "OK");
}

// Does not need the login, used by the login page.
void WebLogin::Status() {
  int resetSeconds = resetOpen ? SecondsLeft(resetStarted + RESETWINDOW - Now()) : 0;
  int banSeconds = SecondsLeft(guard.BanRemaining(ClientAddress(), Now()));
  server->sendHeader("Cache-Control", "no-store");
  server->send(200, "application/json", String("{\"login\":") + (loginEnabled ? "true" : "false") + ",\"reset_seconds\":" + String(resetSeconds) + ",\"ban_seconds\":" + String(banSeconds) + "}");
}

// Does not need the login and is allowed while banned. Only adds the entry at the panel, someone there has to select it.
void WebLogin::StartReset() {
  if (!loginEnabled) {
    server->send(409, "text/plain", "There is no password to reset.");
    return;
  }
  if (MonitorMode) {
    server->send(409, "text/plain", "Not available in monitor mode. Turn the module's power off and on, then try again.");
    return;
  }
  if (PanelPortDetected == 0) {
    server->send(409, "text/plain", "The control panel has not been detected. Check it is connected, then try again.");
    return;
  }
  resetStarted = Now();
  resetOpen = true;
  Serial.println("Web login reset started, waiting for the panel.");
  server->send(200, "text/plain", "OK");
}

void WebLogin::PasswordPage() {
  server->sendHeader("Cache-Control", "no-store");
  server->send_P(200, "text/html", PASSWORD_PAGE_HTML);
}

void WebLogin::ChangePassword() {
  String password = server->arg("new");
  bool remove = server->arg("remove") == "1";
  if (!remove && (password.length() < MINPASSWORD || password.length() > MAXPASSWORD)) {
    server->send(400, "text/plain", "Use a password of " + String(MINPASSWORD) + " to " + String(MAXPASSWORD) + " characters.");
    return;
  }
  if (loginEnabled && !CheckPassword(server->arg("current"))) {
    bool banned = guard.BanRemaining(ClientAddress(), Now()) > 0;
    // Not 401, this browser is still logged in.
    server->send(banned ? 429 : 403, "text/plain", banned ? "Too many wrong passwords, try again in 10 minutes." : "The current password is wrong.");
    return;
  }
  if (remove ? !Remove() : !Save(password)) {
    server->send(500, "text/plain", "The change could not be saved.");
    return;
  }
  if (!remove) {
    SendCookie();
  }
  resetOpen = false;
  server->send(200, "text/plain", "OK");
}

void WebLogin::PanelReset() {
  if (PanelResultShown() && panelResultAccepted) {
    return;  // Repeated message.
  }
  panelResultAccepted = resetOpen;
  panelResultTime = millis();
  panelResultShown = true;
  if (panelResultAccepted) {
    resetRequested = true;
  }
}

bool WebLogin::PanelResultShown() {
  if (panelResultShown && millis() - panelResultTime >= PANELRESULTTIME) {
    panelResultShown = false;
  }
  return panelResultShown;
}

// Adds the reset entry to the list. After it is selected, reports it as the connected network so the panel shows
// that it worked, or as disconnected if the time had run out. The actual WiFi connection is not changed.
void WebLogin::UpdatePanelState(PanelWiFiState &state) {
  if (resetOpen) {
    PanelWiFiAddReset(state);
  }
  if (PanelResultShown()) {
    strlcpy(state.ssid, PANELWIFI_RESETNAME, sizeof(state.ssid));
    state.connected = panelResultAccepted && millis() - panelResultTime >= PANELRESULTDELAY;
  }
}

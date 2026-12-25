#include "PanelWiFiNetwork.h"
#include "NetworkSettings.h"

#define PANELJOINTIMEOUT 25000
// Keep reporting disconnected after a failed join, or the panel could take the old network as success. The original module stays disconnected.
#define PANELFAILEDTIME 120000

struct PanelWiFiRequest {
  enum { SCAN, JOIN, DISCONNECT } type;
  char ssid[PANELWIFI_NAMESIZE + 1];
  char password[PANELWIFI_PASSWORDSIZE + 1];
};

static QueueHandle_t requestQueue;
static portMUX_TYPE stateMux = portMUX_INITIALIZER_UNLOCKED;
static PanelWiFiState savedState = {};  // Uses stateMux. connected is not used here, see GetState.
static volatile bool joinPending = false;
static volatile bool joinFailed = false;
static volatile unsigned long joinFailedTime = 0;

void PanelWiFiNetwork::Setup() {
  String ssid, password;
  LanController::loadWiFiCredentials(ssid, password);
  SetSsid(ssid.c_str());
  requestQueue = xQueueCreate(2, sizeof(PanelWiFiRequest));
  xTaskCreate(Task, "PanelWiFiTask", 4096, NULL, 1, NULL);
}

void PanelWiFiNetwork::Scan() {
  PanelWiFiRequest request = {};
  request.type = PanelWiFiRequest::SCAN;
  xQueueSend(requestQueue, &request, 0);
}

void PanelWiFiNetwork::Join(const char *ssid, const char *password) {
  PanelWiFiRequest request = {};
  request.type = PanelWiFiRequest::JOIN;
  strlcpy(request.ssid, ssid, sizeof(request.ssid));
  strlcpy(request.password, password, sizeof(request.password));
  joinPending = true;  // Report disconnected from now on, until the new network is connected.
  if (xQueueSend(requestQueue, &request, 0) != pdTRUE) {
    joinPending = false;
  }
}

void PanelWiFiNetwork::Disconnect() {
  PanelWiFiRequest request = {};
  request.type = PanelWiFiRequest::DISCONNECT;
  xQueueSend(requestQueue, &request, 0);
}

void PanelWiFiNetwork::GetState(PanelWiFiState &state) {
  portENTER_CRITICAL(&stateMux);
  state = savedState;
  portEXIT_CRITICAL(&stateMux);
  bool failed = joinFailed && millis() - joinFailedTime < PANELFAILEDTIME;
  state.connected = !joinPending && !failed && WiFi.status() == WL_CONNECTED;
}

void PanelWiFiNetwork::SetSsid(const char *ssid) {
  portENTER_CRITICAL(&stateMux);
  strlcpy(savedState.ssid, ssid, sizeof(savedState.ssid));
  portEXIT_CRITICAL(&stateMux);
}

void PanelWiFiNetwork::Task(void *parameter) {
  PanelWiFiRequest request;
  while (true) {
    if (xQueueReceive(requestQueue, &request, pdMS_TO_TICKS(5000)) != pdTRUE) {
      // Use the actual name, it is not the saved one if NetworkSettings was changed to use a fixed network.
      if (WiFi.status() == WL_CONNECTED) {
        SetSsid(WiFi.SSID().c_str());
      }
      continue;
    }
    if (request.type == PanelWiFiRequest::JOIN) {
      JoinNetwork(request.ssid, request.password);
      joinPending = false;
    } else if (request.type == PanelWiFiRequest::DISCONNECT) {
      DisconnectNetwork();
    } else {
      ScanNetworks();
    }
    memset(&request, 0, sizeof(request));
  }
}

// The panel reads the list about 8 seconds after asking for a scan, each attempt takes about 3 seconds.
void PanelWiFiNetwork::ScanNetworks() {
  int found = 0;
  for (int attempt = 0; attempt < 3 && found <= 0; attempt++) {
    if (WiFi.status() != WL_CONNECTED) {
      WiFi.disconnect();  // A scan cannot start during a connection attempt. The reconnect loop in NetworkSettings tries again after.
    }
    // The reconnect loop can also interrupt a scan, it runs every 10 seconds so not twice in a row.
    found = WiFi.scanNetworks(false, false, false, 200);
    if (found <= 0) {
      vTaskDelay(pdMS_TO_TICKS(200));
    }
  }
  if (found < 0) {
    Serial.println("WiFi scan failed.");
    return;
  }

  // One entry for each name, strongest first.
  static PanelNetwork networks[PANELWIFI_MAXNETWORKS];
  int count = 0;
  memset(networks, 0, sizeof(networks));
  while (count < PANELWIFI_MAXNETWORKS) {
    int best = -1;
    for (int i = 0; i < found; i++) {
      String ssid = WiFi.SSID(i);
      bool skip = ssid.isEmpty();  // Hidden.
      for (int n = 0; n < count && !skip; n++) {
        skip = ssid == networks[n].ssid;
      }
      if (!skip && (best < 0 || WiFi.RSSI(i) > WiFi.RSSI(best))) {
        best = i;
      }
    }
    if (best < 0) {
      break;
    }
    strlcpy(networks[count].ssid, WiFi.SSID(best).c_str(), sizeof(networks[count].ssid));
    networks[count].rssi = WiFi.RSSI(best);
    count++;
  }
  WiFi.scanDelete();

  portENTER_CRITICAL(&stateMux);
  memcpy(savedState.networks, networks, sizeof(networks));
  savedState.networkCount = count;
  portEXIT_CRITICAL(&stateMux);
}

// Same location as LanController::saveWiFiCredentials, but without its restart so the modbus relay keeps running.
static void SaveNetwork(String &ssid, String &password) {
  Preferences store;
  store.begin("wifi", false);
  store.putString("wifi_ssid", ssid);
  store.putString("wifi_key", password);
  store.end();

  String savedSsid, savedPassword;
  LanController::loadWiFiCredentials(savedSsid, savedPassword);
  if (savedSsid != ssid || savedPassword != password) {
    LanController::saveWiFiCredentials(ssid, password);  // NetworkSettings was changed to save somewhere else. Restarts.
  }
}

// Only saved once connected, so a mistyped password does not lose the working settings.
void PanelWiFiNetwork::JoinNetwork(const char *newSsid, const char *password) {
  String savedSsid, savedPassword;
  LanController::loadWiFiCredentials(savedSsid, savedPassword);
  String ssid = (newSsid[0] != 0) ? String(newSsid) : savedSsid;
  String newPassword = password;

  joinFailed = false;
  bool joined = false;
  bool valid = !ssid.isEmpty() && newPassword.length() >= 8;  // Shortest WPA password. Networks without one are not supported.
  if (valid) {
    Serial.println("Joining WiFi network set at the panel: " + ssid);
    SetSsid(ssid.c_str());
    // Can be refused if the reconnect loop has just started a connection.
    for (int attempt = 0; attempt < 3; attempt++) {
      WiFi.disconnect(false, false, 1000);
      if (WiFi.begin(ssid.c_str(), newPassword.c_str()) != WL_CONNECT_FAILED) {
        break;
      }
      vTaskDelay(pdMS_TO_TICKS(200));
    }
    unsigned long started = millis();
    while (!joined && millis() - started < PANELJOINTIMEOUT) {
      vTaskDelay(pdMS_TO_TICKS(200));
      joined = WiFi.status() == WL_CONNECTED && WiFi.SSID() == ssid;
    }
  }

  if (joined) {
    if (WiFi.getMode() & WIFI_MODE_AP) {
      WiFi.softAPdisconnect(true);  // Setup network is no longer needed.
    }
    SaveNetwork(ssid, newPassword);
    Serial.println("Joined, WiFi settings saved.");
    return;
  }

  Serial.println("Could not join, WiFi settings not changed.");
  joinFailedTime = millis();
  joinFailed = true;
  if (!valid) {
    return;  // Nothing was disconnected.
  }
  SetSsid(savedSsid.c_str());
  if (savedSsid.isEmpty() || savedPassword.isEmpty()) {
    WiFi.disconnect(false, true);  // Clear the failed details. The setup network is still on.
  } else {
    WiFi.disconnect(false, false, 1000);
    WiFi.begin(savedSsid.c_str(), savedPassword.c_str());
  }
}

// Same as /clearsavedwifi. Restarts, and the setup network is turned on by LanController as there is no saved network.
void PanelWiFiNetwork::DisconnectNetwork() {
  Serial.println("WiFi disconnected at the panel, clearing settings.");
  SetSsid("");
  WiFi.disconnect(false, true);
  vTaskDelay(pdMS_TO_TICKS(2000));  // Time to answer the panel.
  String blank = "";
  LanController::saveWiFiCredentials(blank, blank);
}

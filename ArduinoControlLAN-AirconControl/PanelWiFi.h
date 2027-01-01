#pragma once
#include <stdint.h>
#include <string.h>

// WiFi setup from the control panel, see WiFi setup in Docs/Modbus.md for the registers.
// Only converts between messages and values, the network side is in PanelWiFiNetwork.cpp.

#define PANELWIFI_FIRST 0x0258     // Status.
#define PANELWIFI_CURRENT 0x0259   // Current network.
#define PANELWIFI_SELECTED 0x026A  // Network selected at the panel.
#define PANELWIFI_PASSWORD 0x027B
#define PANELWIFI_SCAN 0x029C      // First network to list, 0 also starts a scan. The next page is 4.
#define PANELWIFI_COUNT 0x029D     // Networks found.
#define PANELWIFI_LIST 0x029E      // Scan list, 4 networks.
#define PANELWIFI_LAST 0x03A2      // The rest is the app account, always blank here.

#define PANELWIFI_NAMESIZE 32
#define PANELWIFI_PASSWORDSIZE 64
#define PANELWIFI_ENTRYREGISTERS 17
#define PANELWIFI_PAGESIZE 4
#define PANELWIFI_MAXNETWORKS 16
#define PANELWIFI_RESETNAME "RESET WEB LOGIN"  // Not a network, selecting it removes the web login. See WebLogin.

struct PanelNetwork {
  char ssid[PANELWIFI_NAMESIZE + 1];
  int8_t rssi;
};

struct PanelWiFiState {
  bool connected;
  char ssid[PANELWIFI_NAMESIZE + 1];
  int networkCount;
  PanelNetwork networks[PANELWIFI_MAXNETWORKS];  // Strongest first.
};

// Put the web login reset first in the list. The last network is dropped if the list is full.
inline void PanelWiFiAddReset(PanelWiFiState &state) {
  if (state.networkCount < PANELWIFI_MAXNETWORKS) {
    state.networkCount++;
  }
  memmove(&state.networks[1], &state.networks[0], sizeof(PanelNetwork) * (state.networkCount - 1));
  memset(&state.networks[0], 0, sizeof(PanelNetwork));
  strcpy(state.networks[0].ssid, PANELWIFI_RESETNAME);
  state.networks[0].rssi = -30;
}

// Text is sent with each pair of characters in reverse order. Output needs size + 1.
inline void PanelWiFiReadText(const uint8_t *data, int size, char *output) {
  int length = 0;
  for (; length < size && data[length ^ 1] != 0; length++) {
    output[length] = data[length ^ 1];
  }
  output[length] = '\0';
}

// Name in 16 registers, then a register with the length or signal strength in the high byte.
inline void PanelWiFiSetEntry(uint8_t *registers, int reg, const char *ssid, uint8_t lastValue) {
  uint8_t *data = registers + (reg - PANELWIFI_FIRST) * 2;
  int length = strnlen(ssid, PANELWIFI_NAMESIZE);
  for (int i = 0; i < length; i++) {
    data[i ^ 1] = ssid[i];
  }
  data[PANELWIFI_NAMESIZE] = lastValue;
}

// Creates the reply to a read request for these registers, without the CRC. Returns the length, 0 = not a request for them.
// listStart is the last value written to the scan register.
inline int PanelWiFiReadReply(const PanelWiFiState &state, int listStart, const uint8_t *msg, int msgLength, uint8_t *reply, int replySize) {
  if (msgLength != 8 || msg[1] != 0x03) {
    return 0;
  }
  int first = (msg[2] << 8) | msg[3];
  int count = (msg[4] << 8) | msg[5];
  if (first < PANELWIFI_FIRST || count < 1 || count > 125 || first + count - 1 > PANELWIFI_LAST || 3 + count * 2 > replySize) {
    return 0;
  }

  uint8_t registers[(PANELWIFI_LAST - PANELWIFI_FIRST + 1) * 2] = { 0 };
  registers[1] = state.connected ? 0x00 : 0x21;
  PanelWiFiSetEntry(registers, PANELWIFI_CURRENT, state.ssid, strnlen(state.ssid, PANELWIFI_NAMESIZE));
  registers[(PANELWIFI_COUNT - PANELWIFI_FIRST) * 2 + 1] = state.networkCount;
  for (int i = 0; i < PANELWIFI_PAGESIZE; i++) {
    int n = listStart + i;
    if (n >= state.networkCount) {
      break;
    }
    PanelWiFiSetEntry(registers, PANELWIFI_LIST + i * PANELWIFI_ENTRYREGISTERS, state.networks[n].ssid, (uint8_t)state.networks[n].rssi);
  }

  reply[0] = msg[0];
  reply[1] = 0x03;
  reply[2] = count * 2;
  memcpy(reply + 3, registers + (first - PANELWIFI_FIRST) * 2, count * 2);
  return 3 + count * 2;
}

// Register of a complete write request for the network, password or scan, 0 = something else. The data starts at msg + 7.
inline int PanelWiFiWriteRegister(const uint8_t *msg, int msgLength) {
  if (msgLength < 11 || msg[1] != 0x10) {
    return 0;
  }
  int first = (msg[2] << 8) | msg[3];
  int count = (msg[4] << 8) | msg[5];
  if (msg[6] != count * 2 || msgLength != 9 + count * 2) {
    return 0;
  }
  if ((first == PANELWIFI_SELECTED && count == PANELWIFI_ENTRYREGISTERS) || (first == PANELWIFI_PASSWORD && count == 33) || (first == PANELWIFI_SCAN && count == 1)) {
    return first;
  }
  return 0;
}

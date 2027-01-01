#pragma once
#include <stdint.h>
#include <string.h>

// Counts wrong passwords for each IP address, and bans the address after too many.
// Times are in milliseconds since the module started, 64 bit so they do not wrap. Kept in memory only.

#define LOGINGUARD_MAXFAILURES 5
#define LOGINGUARD_BANTIME 600000  // 10 minutes. Wrong passwords are also forgotten after this long.
#define LOGINGUARD_ADDRESSES 32

class LoginGuard {
public:
  // Milliseconds until the address can try again, 0 = not banned.
  int64_t BanRemaining(uint32_t address, int64_t now) {
    Entry *entry = Find(address, now);
    return (entry != nullptr && entry->failures >= LOGINGUARD_MAXFAILURES) ? entry->started + LOGINGUARD_BANTIME - now : 0;
  }

  void Failed(uint32_t address, int64_t now) {
    Entry *entry = Find(address, now);
    if (entry == nullptr) {
      entry = Replace(now);
      entry->address = address;
      entry->failures = 0;
      entry->started = now;
    }
    if (entry->failures < LOGINGUARD_MAXFAILURES && ++entry->failures == LOGINGUARD_MAXFAILURES) {
      entry->started = now;  // The ban starts from the last failure.
    }
  }

  void Succeeded(uint32_t address, int64_t now) {
    Entry *entry = Find(address, now);
    if (entry != nullptr) {
      entry->failures = 0;
    }
  }

  void Clear() {
    memset(entries, 0, sizeof(entries));
  }

private:
  struct Entry {
    uint32_t address;
    int failures;  // 0 = not used.
    int64_t started;
  };
  Entry entries[LOGINGUARD_ADDRESSES] = {};

  static bool InUse(const Entry &entry, int64_t now) {
    return entry.failures > 0 && now - entry.started < LOGINGUARD_BANTIME;
  }

  Entry *Find(uint32_t address, int64_t now) {
    for (Entry &entry : entries) {
      if (entry.address == address && InUse(entry, now)) {
        return &entry;
      }
    }
    return nullptr;
  }

  // An unused entry, or the oldest. Addresses that are not banned are replaced first.
  Entry *Replace(int64_t now) {
    Entry *best = &entries[0];
    for (Entry &entry : entries) {
      if (!InUse(entry, now)) {
        return &entry;
      }
      bool banned = entry.failures >= LOGINGUARD_MAXFAILURES;
      bool bestBanned = best->failures >= LOGINGUARD_MAXFAILURES;
      if (banned != bestBanned ? bestBanned : entry.started < best->started) {
        best = &entry;
      }
    }
    return best;
  }
};

#pragma once

// Modbus debugging page, served at /modbus.
// Starts and stops the message capture with /command and shows the messages from /capture. Error counters are from /errors.
static const char CAPTURE_PAGE_HTML[] = R"rawliteral(<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Modbus Capture</title>
  <link rel="icon" href="data:,">
  <style>
    /* Same styling as ControlPage.h */
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }

    body {
      height: 100vh;
      height: 100dvh;
      padding: 1rem;
      background: #0a0e1a;
      color: #d6fff0;
      color-scheme: dark;
      font: 1rem/1.4 system-ui, sans-serif;
    }

    main {
      display: flex;
      flex-direction: column;
      height: 100%;
      max-width: 960px;
      margin: 0 auto;
      padding: 1.25rem;
      border: 1px solid #1c4a41;
      border-radius: 6px;
      background: #0c1620;
    }

    h1 { font-size: 1.4rem; font-weight: 600; }
    a { color: #6ee7bf; }
    header { display: flex; align-items: baseline; justify-content: space-between; gap: 1rem; }
    #message { min-height: 1.4em; margin-top: 0.25rem; color: #8dbcab; font-size: 0.9rem; }
    #message.error { color: #ff9090; }

    #errors { margin-top: 0.5rem; color: #8dbcab; font-size: 0.85rem; list-style: none; }
    #errors .high { color: #ff9090; font-weight: 600; }

    .tools { display: flex; flex-wrap: wrap; gap: 0.5rem; margin: 1rem 0; }
    button, select {
      min-height: 44px;
      padding: 0.5rem 0.75rem;
      border: 1px solid #27705e;
      border-radius: 4px;
      background: #0f2529;
      color: inherit;
      font: inherit;
    }
    button { cursor: pointer; }
    button:hover { background: #15363a; }
    button:disabled { opacity: 0.45; cursor: default; }
    #toggle { background: #00d98b; border-color: #00d98b; color: #04140e; font-weight: 600; }
    select { flex: 1; min-width: 10rem; }
    button:focus-visible, select:focus-visible, a:focus-visible, #log:focus-visible { outline: 2px solid #fff; outline-offset: 2px; }

    #log { flex: 1; min-height: 0; overflow-y: auto; border: 1px solid #1c3a38; border-radius: 4px; background: #080f17; }
    #empty { padding: 1rem; color: #8dbcab; }
    #rows { list-style: none; }
    #rows li { padding: 0.4rem 0.75rem; border-bottom: 1px solid #14272b; font-size: 0.85rem; }
    #rows span { margin-right: 0.75rem; }
    #rows .time { color: #8dbcab; font-variant-numeric: tabular-nums; }
    #rows .device { font-weight: 600; }
    #rows .sent { color: #ffd27a; }
    #rows code { display: block; color: #a9d9ca; font: 0.8rem/1.5 ui-monospace, Consolas, monospace; overflow-wrap: anywhere; }
    .note { margin-top: 0.75rem; color: #8dbcab; font-size: 0.8rem; }
  </style>
</head>
<body>
  <main>
    <header><h1>Modbus Capture</h1><a href="/">Control page</a></header>
    <p id="message" role="status">Connecting...</p>
    <ul id="errors" aria-label="Receive errors since the module started"></ul>

    <div class="tools">
      <button type="button" id="toggle" disabled>Start capture</button>
      <select id="filter" aria-label="Show messages for">
        <option value="">All devices</option>
      </select>
      <button type="button" id="save" disabled>Save as text</button>
    </div>

    <div id="log" tabindex="0" role="region" aria-label="Captured messages">
      <p id="empty">No messages. Start the capture to record modbus traffic, this clears any previous capture.</p>
      <ul id="rows"></ul>
    </div>
    <p class="note">Captures can include the WiFi network name, MAC address and serial numbers, check them before sharing.</p>
  </main>

  <script>
    const POLL_MS = 1000;
    const MAX_ROWS = 2000;
    const ERRORS_POLLS = 5;       // Update the error counters every 5th poll.
    const HIGH_ERROR_PERCENT = 2;
    const MIN_COUNT = 100;        // Messages needed before showing a high error rate.
    const DEVICES = {
      0x02: 'Evap unit', 0x8C: 'Heater or zone control', 0x8D: 'Heater unit', 0x97: 'Control panel 2',
      0xD4: 'Zone control', 0xD5: 'Zone control', 0xD6: 'Zone control', 0xEB: 'WiFi module'
    };

    const $ = id => document.getElementById(id);
    let frames = [];
    let next = 0;            // Next message number to request.
    let missed = 0;
    let enabled = false;
    let connected = false;
    let failures = 0;
    let panelPort = 0;
    let polls = 0;
    let error = '';
    let busy = false;

    const hexByte = n => n.toString(16).toUpperCase().padStart(2, '0');
    const deviceName = id => (DEVICES[id] || 'Unknown') + ' (' + hexByte(id) + ')';
    const spaced = hex => hex.match(/../g).join(' ');

    // Requests and replies only differ by length, see Docs/Modbus.md.
    function describe(bytes) {
      const register = () => 'register ' + hexByte(bytes[2]) + ' ' + hexByte(bytes[3]) + ', count ' + (bytes[4] << 8 | bytes[5]);
      if (bytes[1] === 0x03) {
        return bytes.length === 8 ? 'Read request, ' + register() : 'Read reply, ' + bytes[2] + ' bytes';
      }
      if (bytes[1] === 0x10 && bytes.length >= 8) {
        return (bytes.length === 8 ? 'Write reply, ' : 'Write request, ') + register();
      }
      return 'Function ' + hexByte(bytes[1]);
    }

    function source(port) {
      if (port === 0) return 'Sent by this module';
      if (!panelPort) return 'Port ' + port;
      return port === panelPort ? 'From panel' : 'From unit side';
    }

    function addRow(frame) {
      const bytes = frame.hex.match(/../g).map(pair => parseInt(pair, 16));
      const row = document.createElement('li');
      const add = (tag, className, text) => {
        const element = document.createElement(tag);
        element.className = className;
        element.textContent = text;
        row.append(element);
      };
      add('span', 'time', (frame.t / 1000).toFixed(3));
      add('span', 'device', deviceName(bytes[0]));
      add('span', '', describe(bytes));
      add('span', frame.s === 0 ? 'sent' : 'time', source(frame.s));
      add('code', '', spaced(frame.hex));
      row.dataset.device = bytes[0];
      row.hidden = $('filter').value !== '' && $('filter').value !== String(bytes[0]);
      $('rows').append(row);

      if (![...$('filter').options].some(option => option.value === String(bytes[0]))) {
        $('filter').add(new Option(deviceName(bytes[0]), bytes[0]));
      }
    }

    function clearRows() {
      frames = [];
      next = 0;
      missed = 0;
      $('rows').replaceChildren();
    }

    function render() {
      $('toggle').disabled = !connected || busy;
      $('toggle').textContent = enabled ? 'Stop capture' : 'Start capture';
      $('save').disabled = !frames.length;
      $('empty').hidden = frames.length > 0;
      let text = 'Connecting...';
      if (error) text = error;
      else if (failures >= 3) text = 'Module is not responding, retrying...';
      else if (connected) {
        text = (enabled ? 'Capturing, ' : 'Stopped, ') + frames.length + ' messages';
        if (missed) text += ', ' + missed + ' missed';
      }
      if ($('message').textContent !== text) $('message').textContent = text;
      $('message').classList.toggle('error', !!error || failures >= 3);
    }

    async function getJson(path) {
      const response = await fetch(path, { cache: 'no-store', signal: AbortSignal.timeout(8000) });
      if (response.status === 401 || response.status === 429) location.reload();   // Shows the login page.
      if (!response.ok) throw new Error(response.status);
      return response.json();
    }

    async function updateErrors() {
      const counts = await getJson('/errors');
      const lines = [];
      const add = (text, percent, total) => {
        const high = total >= MIN_COUNT && percent >= HIGH_ERROR_PERCENT;
        const line = document.createElement('li');
        line.textContent = text + (high ? ' - high, check the RS485 module and wiring' : '');
        line.classList.toggle('high', high);
        lines.push(line);
      };
      for (const port of [1, 2]) {
        const messages = counts['port' + port + '_messages'];
        const errors = counts['port' + port + '_errors'];
        const percent = counts['port' + port + '_error_percent'];
        const side = !counts.panel_port ? '' : port === counts.panel_port ? ' (panel)' : ' (unit side)';
        add('Port ' + port + side + ': ' + messages + ' messages, ' + errors + ' errors (' + percent + '%)', percent, messages + errors);
      }
      add('Unit requests: ' + counts.unit_requests + ', ' + counts.unit_no_reply + ' without a reply (' + counts.unit_no_reply_percent + '%)',
        counts.unit_no_reply_percent, counts.unit_requests);
      if (!counts.counting) add('Error counting is paused while serial output is on.', 0, 0);
      $('errors').replaceChildren(...lines);
    }

    async function update() {
      if (polls++ % ERRORS_POLLS === 0) await updateErrors();
      if (!panelPort) panelPort = (await getJson('/raw')).panel_port;
      let capture = await getJson('/capture?since=' + next);
      if (capture.total < next) {   // Restarted by another page or a module restart.
        clearRows();
        capture = await getJson('/capture');
      }
      enabled = capture.enabled;
      const log = $('log');
      const atEnd = log.scrollHeight - log.scrollTop - log.clientHeight < 40;
      for (const frame of capture.frames) {
        if (frame.seq < next) continue;
        if (frames.length) missed += frame.seq - next;
        next = frame.seq + 1;
        frames.push(frame);
        addRow(frame);
      }
      while (frames.length > MAX_ROWS) {
        frames.shift();
        $('rows').firstChild.remove();
      }
      if (atEnd) log.scrollTop = log.scrollHeight;   // Follow new messages unless scrolled up.
    }

    async function poll() {
      if (!document.hidden && !busy) {
        busy = true;
        try {
          await update();
          connected = true;
          failures = 0;
        } catch (e) {
          failures++;
          if (failures >= 3) connected = false;
        }
        busy = false;
        render();
      }
      setTimeout(poll, POLL_MS);
    }

    $('toggle').addEventListener('click', async () => {
      const start = !enabled;
      while (busy) await new Promise(resolve => setTimeout(resolve, 50));   // Let the current update finish.
      busy = true;
      error = '';
      render();
      try {
        const response = await fetch('/command', {
          method: 'POST',
          headers: { 'Content-Type': 'text/plain' },
          body: start ? 'capture=on' : 'capture=off',
          signal: AbortSignal.timeout(8000)
        });
        if (!response.ok) throw new Error(response.status);
        if (start) clearRows();
        enabled = start;
      } catch (e) {
        error = start ? 'Could not start the capture.' : 'Could not stop the capture.';
      }
      busy = false;
      render();
    });

    $('filter').addEventListener('change', () => {
      for (const row of $('rows').children) {
        row.hidden = $('filter').value !== '' && $('filter').value !== row.dataset.device;
      }
      $('log').scrollTop = $('log').scrollHeight;
    });

    $('save').addEventListener('click', () => {
      const lines = frames.map(frame => (frame.t / 1000).toFixed(3) + ' S' + frame.s + ' ' + spaced(frame.hex));
      const link = document.createElement('a');
      link.href = URL.createObjectURL(new Blob([lines.join('\r\n') + '\r\n'], { type: 'text/plain' }));
      link.download = 'modbus-capture.txt';
      link.click();
      setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    });

    poll();
  </script>
</body>
</html>
)rawliteral";

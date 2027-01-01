#pragma once

// Main control page, served at /.
// Reads /api and /systeminfo, and sends commands to /command. No external files, so it also works from the setup access point.
static const char CONTROL_PAGE_HTML[] = R"rawliteral(<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>HVAC Control</title>
  <link rel="icon" href="data:,">
  <style>
    *, *::before, *::after { box-sizing: border-box; margin: 0; padding: 0; }
    [hidden] { display: none !important; }

    body {
      min-height: 100vh;
      padding: 1rem;
      background: #0a0e1a;
      color: #d6fff0;
      color-scheme: dark;
      font: 1rem/1.4 system-ui, sans-serif;
    }

    main {
      max-width: 460px;
      margin: 0 auto;
      padding: 1.5rem 1.25rem;
      border: 1px solid #1c4a41;
      border-radius: 6px;
      background: #0c1620;
    }

    h1 { font-size: 1.4rem; font-weight: 600; }
    h2 { font-size: 1rem; font-weight: 600; }
    section { margin-top: 1.5rem; padding-top: 1.25rem; border-top: 1px solid #1c3a38; }
    .row { display: flex; align-items: center; justify-content: space-between; gap: 0.75rem; }
    .muted { color: #8dbcab; font-size: 0.9rem; }
    #message { min-height: 1.4em; margin-top: 0.25rem; }
    #message.error { color: #ff9090; }

    button {
      min-height: 44px;
      padding: 0.5rem 0.75rem;
      border: 1px solid #27705e;
      border-radius: 4px;
      background: #0f2529;
      color: inherit;
      font: inherit;
      cursor: pointer;
    }
    button:hover { background: #15363a; }
    button[aria-pressed="true"] { background: #00d98b; border-color: #00d98b; color: #04140e; font-weight: 600; }
    button.pending { opacity: 0.65; }
    button:focus-visible, input:focus-visible, select:focus-visible, a:focus-visible { outline: 2px solid #fff; outline-offset: 2px; }
    fieldset { border: 0; min-width: 0; }
    fieldset:disabled { opacity: 0.45; }
    fieldset:disabled button { cursor: default; }

    #show-all { width: 100%; margin-top: 0.5rem; border-color: transparent; background: none; color: #6ee7bf; text-decoration: underline; }
    #modes { display: grid; grid-template-columns: 1fr 1fr; gap: 0.5rem; margin-top: 1.25rem; }

    .slider { display: flex; align-items: center; gap: 0.75rem; margin-top: 0.6rem; }
    .slider button { width: 44px; flex: none; font-size: 1.3rem; line-height: 1; padding: 0; }
    .slider input { flex: 1; min-width: 0; height: 44px; accent-color: #00d98b; }
    .value { font-size: 1.4rem; font-weight: 600; font-variant-numeric: tabular-nums; }
    .value.pending { opacity: 0.6; }

    select { min-height: 44px; padding: 0.5rem 0.75rem; border: 1px solid #27705e; border-radius: 4px; background: #0f2529; color: inherit; font: inherit; }
    nav { max-width: 460px; margin: 1rem auto 0; border: 1px solid #1c4a41; border-radius: 6px; background: #0c1620; overflow: hidden; }
    nav a { display: flex; align-items: center; justify-content: space-between; gap: 1rem; min-height: 48px; padding: 0.5rem 1.25rem; color: inherit; text-decoration: none; }
    nav a + a { border-top: 1px solid #1c3a38; }
    nav a:hover { background: #15363a; }
    nav a:focus-visible { outline-offset: -2px; }
    nav span { color: #8dbcab; font-size: 0.85rem; text-align: right; }
  </style>
</head>
<body>
  <main>
    <h1 id="name">HVAC Control</h1>
    <p id="message" class="muted" role="status">Connecting...</p>

    <fieldset id="controls" disabled>
      <div id="modes" role="group" aria-label="Mode">
        <button type="button" data-mode="off">Off</button>
        <button type="button" data-mode="4">Heat</button>
        <button type="button" data-mode="2">Cool (Manual)</button>
        <button type="button" data-mode="3">Cool (Auto)</button>
        <button type="button" data-mode="0">Fan (External)</button>
        <button type="button" data-mode="1">Fan (Recycle)</button>
      </div>
      <button type="button" id="show-all" hidden></button>

      <section id="fan">
        <div class="row"><h2>Fan speed</h2><span class="value" id="fanspeed-value"></span></div>
        <div class="slider">
          <button type="button" data-step="-1" data-for="fanspeed" aria-label="Decrease fan speed">&minus;</button>
          <input type="range" id="fanspeed" min="1" max="10" aria-label="Fan speed">
          <button type="button" data-step="1" data-for="fanspeed" aria-label="Increase fan speed">+</button>
        </div>
      </section>

      <section id="zone1">
        <div class="row">
          <div><h2 id="zone1-name">Zone 1</h2><p class="muted" id="zone1-now"></p></div>
          <button type="button" id="zone1-toggle"></button>
        </div>
        <div id="zone1-target">
          <div class="row"><span class="muted">Target</span><span class="value" id="temp-value"></span></div>
          <div class="slider">
            <button type="button" data-step="-1" data-for="temp" aria-label="Decrease zone 1 target">&minus;</button>
            <input type="range" id="temp" min="0" max="28" aria-label="Zone 1 target temperature">
            <button type="button" data-step="1" data-for="temp" aria-label="Increase zone 1 target">+</button>
          </div>
        </div>
      </section>

      <section id="zone2">
        <div class="row">
          <div><h2 id="zone2-name">Zone 2</h2><p class="muted" id="zone2-now"></p></div>
          <button type="button" id="zone2-toggle"></button>
        </div>
        <div id="zone2-target">
          <div class="row"><span class="muted">Target</span><span class="value" id="temp2-value"></span></div>
          <div class="slider">
            <button type="button" data-step="-1" data-for="temp2" aria-label="Decrease zone 2 target">&minus;</button>
            <input type="range" id="temp2" min="0" max="28" aria-label="Zone 2 target temperature">
            <button type="button" data-step="1" data-for="temp2" aria-label="Increase zone 2 target">+</button>
          </div>
        </div>
      </section>

      <section class="row">
        <label for="zones" class="muted">Heater zones on this system</label>
        <select id="zones">
          <option value="1">1 (no zoning)</option>
          <option value="2">2</option>
        </select>
      </section>
    </fieldset>
  </main>

  <nav aria-label="Module">
    <a href="/wifi">WiFi Setup <span>Change network</span></a>
    <a href="/password">Login Password <span>Set, change or turn off</span></a>
    <a href="/network">Network Info <span>IP address and signal</span></a>
    <a href="/modbus">Modbus Capture <span>View live messages</span></a>
    <a href="/raw">Modbus Info <span>Unit status and raw data</span></a>
    <a href="/systeminfo">System Info <span>Models, serial numbers and versions</span></a>
    <a href="/api">Status JSON <span>For integrations</span></a>
    <a href="/restart" id="restart">Restart Module <span>Reconnects when ready</span></a>
  </nav>

  <script>
    const POLL_MS = 2000;
    const INFO_MS = 30000;        // System info rarely changes, so it is read less often.
    const CONFIRM_MS = 15000;     // Time allowed for the panel to report a change, normally about 2 seconds.
    const NO_SENSOR = 157;        // Reported when there is no temperature sensor.
    const FAN_EXTERNAL = 0, FAN_RECYCLE = 1, COOL_MANUAL = 2, COOL_AUTO = 3, HEAT = 4;

    const $ = id => document.getElementById(id);
    const sliders = ['fanspeed', 'temp', 'temp2'];
    const pending = {};           // Requested values not yet reported by the panel: {value, expires}.
    const timers = {};
    let showAll = localStorage.getItem('showAllModes') === '1';
    let status = null;            // Values from /api and /systeminfo.
    let info = null;
    let infoTime = 0;
    let failures = 0;
    let restarting = false;
    let error = '';
    let queue = Promise.resolve();

    // Value reported by the panel for each control.
    function reported(key) {
      switch (key) {
        case 'mode': return status.system_power ? status.system_mode : 'off';
        case 'fanspeed': return status.system_mode === FAN_RECYCLE ? status.heater_fanspeed : status.evap_fanspeed;
        case 'temp': return status.target_temp;
        case 'temp2': return status.target_temp_zone2;
        case 'zones': return status.zones;
        case 'zone1': return status.heater_zone1_enabled;
        case 'zone2': return status.heater_zone2_enabled;
      }
    }

    const current = key => key in pending ? pending[key].value : reported(key);

    function setMessage(text, isError) {
      if ($('message').textContent !== text) $('message').textContent = text;
      $('message').classList.toggle('error', !!isError);
    }

    // Modes that need a unit which has not replied to the panel. Everything is available until detection is done.
    function unavailable(mode) {
      if (!status.unit_detection_done) return false;
      if (mode === HEAT || mode === FAN_RECYCLE) return !status.heater_detected;
      if (mode === FAN_EXTERNAL || mode === COOL_MANUAL || mode === COOL_AUTO) return !status.evap_detected;
      return false;
    }

    function render() {
      const online = status && failures < 3 && !restarting;
      $('controls').disabled = !online;
      if (restarting) setMessage('Restarting...');
      else if (failures >= 3) setMessage('Module is not responding, retrying...', true);
      else if (!status) setMessage('Connecting...');
      else if (error) setMessage(error, true);
      else if (Object.keys(pending).length) setMessage('Waiting for the panel...');
      else setMessage('Connected');
      if (!status) return;

      $('name').textContent = status.module_name;
      const mode = current('mode');
      for (const button of document.querySelectorAll('[data-mode]')) {
        const selected = button.dataset.mode === String(mode);
        button.setAttribute('aria-pressed', selected);
        button.classList.toggle('pending', selected && 'mode' in pending);
        button.hidden = !showAll && !selected && unavailable(Number(button.dataset.mode));
      }
      $('show-all').hidden = ![0, 1, 2, 3, 4].some(unavailable);
      $('show-all').textContent = showAll ? 'Hide modes for units not detected' : 'Show all modes';

      $('fan').hidden = ![FAN_EXTERNAL, FAN_RECYCLE, COOL_MANUAL].includes(mode);
      $('zone1-target').hidden = mode !== HEAT && mode !== COOL_AUTO;
      $('zone2-target').hidden = mode !== HEAT;

      for (const key of sliders) {
        const value = current(key);
        $(key).value = value;
        const known = key !== 'fanspeed' || value > 0;   // Speed reads 0 while changing modes.
        $(key + '-value').textContent = !known ? '-' : key === 'fanspeed' ? value : value + '\u00B0C';
        $(key + '-value').classList.toggle('pending', key in pending);
      }

      const zones = current('zones');
      $('zones').value = zones;
      for (const zone of [1, 2]) {
        const key = 'zone' + zone;
        const temperature = status[key + '_temp_sensor'];
        const known = temperature > 0 && temperature !== NO_SENSOR;
        const name = status[key + '_name'] || 'Zone ' + zone;
        const on = !!current(key);
        $(key).hidden = zone > zones || !known && mode !== HEAT && (zone === 2 || mode !== COOL_AUTO);
        $(key + '-name').textContent = name;
        $(key + '-now').textContent = known ? 'Now ' + (zone === 1 ? temperature.toFixed(1) : temperature) + '\u00B0C' : '';
        $(key + '-toggle').hidden = mode !== HEAT || zones === 1;
        $(key + '-toggle').textContent = on ? 'On' : 'Off';
        $(key + '-toggle').setAttribute('aria-pressed', on);
        $(key + '-toggle').setAttribute('aria-label', name + ' heating');
        $(key + '-toggle').classList.toggle('pending', key in pending);
      }
    }

    // Commands are sent one at a time and in order.
    function send(key, commands) {
      const entry = pending[key];
      queue = queue.then(async () => {
        try {
          for (const command of commands) {
            const response = await fetch('/command', {
              method: 'POST',
              headers: { 'Content-Type': 'text/plain' },
              body: command,
              signal: AbortSignal.timeout(8000)
            });
            if (!response.ok) throw new Error(await response.text());
          }
          entry.expires = Date.now() + CONFIRM_MS;
        } catch (e) {
          if (pending[key] === entry) delete pending[key];
          error = 'Command failed, check the current settings.';
          render();
        }
      });
    }

    function request(key, value) {
      error = '';
      pending[key] = { value, expires: Infinity };
    }

    function setMode(value) {
      // Settings waiting on the previous mode no longer apply.
      for (const key of Object.keys(timers)) clearTimeout(timers[key]);
      for (const key of Object.keys(pending)) delete pending[key];
      request('mode', value);
      if (value === 'off') send('mode', ['power=off']);
      else if (value === HEAT) send('mode', ['mode=4', 'zone1=on', 'power=on']);
      else send('mode', ['mode=' + value, 'power=on']);
      render();
    }

    function setSlider(key, value) {
      const input = $(key);
      value = Math.min(Number(input.max), Math.max(Number(input.min), value));
      request(key, value);
      clearTimeout(timers[key]);
      timers[key] = setTimeout(() => send(key, [key + '=' + value]), 500);   // Only send the final value.
      render();
    }

    async function getJson(path) {
      const response = await fetch(path, { cache: 'no-store', signal: AbortSignal.timeout(5000) });
      if (response.status === 401 || response.status === 429) location.reload();   // Shows the login page.
      if (!response.ok) throw new Error(response.status);
      return response.json();
    }

    async function poll() {
      if (!document.hidden) {
        try {
          if (!info || !info.unit_detection_done || 'zones' in pending || Date.now() - infoTime > INFO_MS) {
            info = await getJson('/systeminfo');
            infoTime = Date.now();
          }
          status = { ...info, ...await getJson('/api') };
          failures = 0;
          restarting = false;
          for (const key of Object.keys(pending)) {
            if (pending[key].expires === Infinity) continue;   // Not sent yet.
            if (reported(key) === pending[key].value) {
              delete pending[key];
            } else if (Date.now() > pending[key].expires) {
              delete pending[key];
              error = 'The panel did not confirm the last change.';
            }
          }
        } catch (e) {
          failures++;
        }
        render();
      }
      setTimeout(poll, POLL_MS);
    }

    for (const button of document.querySelectorAll('[data-mode]')) {
      const value = button.dataset.mode === 'off' ? 'off' : Number(button.dataset.mode);
      button.addEventListener('click', () => setMode(value));
    }
    $('zones').addEventListener('change', () => {
      const zones = Number($('zones').value);
      request('zones', zones);
      send('zones', ['zones=' + zones]);
      render();
    });
    $('show-all').addEventListener('click', () => {
      showAll = !showAll;
      localStorage.setItem('showAllModes', showAll ? '1' : '0');
      render();
    });
    for (const button of document.querySelectorAll('[data-step]')) {
      const key = button.dataset.for;
      button.addEventListener('click', () => setSlider(key, current(key) + Number(button.dataset.step)));
    }
    for (const key of sliders) {
      $(key).addEventListener('input', () => setSlider(key, Number($(key).value)));
    }
    for (const key of ['zone1', 'zone2']) {
      $(key + '-toggle').addEventListener('click', () => {
        const on = current(key) ? 0 : 1;
        request(key, on);
        send(key, [key + (on ? '=on' : '=off')]);
        render();
      });
    }

    $('restart').addEventListener('click', async event => {
      event.preventDefault();   // Stay on this page, reloading /restart would restart the module again.
      if (!confirm('Restart the module? The link between the control panel and the unit drops out until it is back.')) return;
      try {
        const response = await fetch('/restart', { cache: 'no-store', signal: AbortSignal.timeout(8000) });
        if (!response.ok) throw new Error(response.status);
        restarting = true;
        info = null;
        error = '';
        for (const key of Object.keys(pending)) delete pending[key];
      } catch (e) {
        error = 'Restart request failed.';
      }
      render();
    });

    poll();
  </script>
</body>
</html>
)rawliteral";

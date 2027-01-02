#pragma once

// Login page, shown in place of any page when the login is needed. Includes the reset from the control panel.
static const char LOGIN_PAGE_HTML[] = R"rawliteral(<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Login</title>
  <link rel="icon" href="data:,">
  <style>
    /* Same styling as ControlPage.h */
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
    p { margin-top: 0.5rem; }
    ol { margin: 0.75rem 0 0 1.25rem; }
    li { margin-top: 0.4rem; }
    .muted, .status { color: #8dbcab; font-size: 0.9rem; }
    .status { min-height: 1.4em; }
    .status.error { color: #ff9090; }
    label { display: block; margin: 1.25rem 0 0.4rem; font-weight: 600; }

    input, button {
      width: 100%;
      min-height: 44px;
      padding: 0.5rem 0.75rem;
      border: 1px solid #27705e;
      border-radius: 4px;
      background: #0f2529;
      color: inherit;
      font: inherit;
    }

    button { margin-top: 1rem; cursor: pointer; }
    button:hover { background: #15363a; }
    button.main { background: #00d98b; border-color: #00d98b; color: #04140e; font-weight: 600; }
    button.main:hover { background: #2be6a2; }
    button.link { border-color: transparent; background: none; color: #6ee7bf; text-decoration: underline; }
    button:disabled { opacity: 0.45; cursor: default; }
    button:focus-visible, input:focus-visible, a:focus-visible { outline: 2px solid #fff; outline-offset: 2px; }
    a { color: #6ee7bf; }
    footer { max-width: 460px; margin: 1rem auto 0; text-align: center; }
    footer a { display: inline-block; padding: 0.5rem 0; }
  </style>
</head>
<body>
  <main>
    <h1>Login</h1>
    <p id="status" class="status" role="status"></p>

    <form id="form">
      <input type="text" name="username" value="admin" autocomplete="username" hidden>
      <label for="password">Password</label>
      <input type="password" id="password" autocomplete="current-password" required autofocus>
      <button type="submit" id="submit" class="main">Log in</button>
    </form>
    <button type="button" id="forgot" class="link" aria-expanded="false" aria-controls="reset">Forgot password?</button>

    <section id="reset" hidden>
      <h2>Reset from the control panel</h2>
      <p class="muted">This removes the password. WiFi and other settings are not changed.</p>
      <ol>
        <li>Press Start reset below. You then have 10 minutes.</li>
        <li>On the control panel, select <strong>Settings</strong>.</li>
        <li>On the General tab, select <strong>Wi-Fi Smart App Setup</strong> and wait for it to load.</li>
        <li>Select <strong>Wi-Fi Connection</strong>.</li>
        <li>Select <strong>Modify Wi-Fi Connection</strong>. Do not select Disconnect From Wi-Fi, it clears the saved network.</li>
        <li>Select <strong>RESET WEB LOGIN</strong> from the list of networks. If it is not listed, go back and open the list again.</li>
        <li>Enter any 8 characters as the password, such as 12345678, and accept. Do not use a real password.</li>
      </ol>
      <p class="muted">This page shows when the reset is done. The panel can show RESET WEB LOGIN as the network for about 30 seconds, then shows your WiFi network again.</p>
      <button type="button" id="start">Start reset</button>
      <p id="reset-status" class="status" role="status"></p>
    </section>

    <section id="done" hidden>
      <h2>Password removed</h2>
      <p>Anyone on the network can use the module until a new password is set.</p>
      <p><a href="/password">Set a new password</a></p>
      <p><a href="/">Continue without a password</a></p>
    </section>
  </main>

  <script>
    const $ = id => document.getElementById(id);

    function show(id, text, isError) {
      if ($(id).textContent !== text) $(id).textContent = text;
      $(id).classList.toggle('error', !!isError);
    }

    const post = (path, values) => fetch(path, { method: 'POST', body: new URLSearchParams(values), signal: AbortSignal.timeout(8000) });
    let resetting = false;
    let banned = false;

    const minutes = seconds => seconds >= 60 ? Math.ceil(seconds / 60) + ' minutes' : seconds + ' seconds';

    async function update() {
      try {
        const response = await fetch('/login/status', { cache: 'no-store', signal: AbortSignal.timeout(5000) });
        if (!response.ok) throw new Error(response.status);
        const state = await response.json();
        if (!state.login) {
          if (!resetting) { location.replace('/'); return; }
          for (const id of ['form', 'forgot', 'reset', 'status']) $(id).hidden = true;
          $('done').hidden = false;
          return true;
        }
        if (state.ban_seconds > 0) show('status', 'Too many wrong passwords. Try again in ' + minutes(state.ban_seconds) + '.', true);
        else if (banned) show('status', '');
        banned = state.ban_seconds > 0;
        $('submit').disabled = banned;
        if (state.reset_seconds > 0) {
          resetting = true;
          $('reset').hidden = false;
          show('reset-status', 'Waiting for the control panel, ' + minutes(state.reset_seconds) + ' left.');
        } else if (resetting) {
          resetting = false;
          show('reset-status', 'The time ran out, press Start reset to try again.', true);
        }
        $('start').disabled = resetting;
        $('forgot').setAttribute('aria-expanded', !$('reset').hidden);
      } catch (e) {
        if (resetting) show('reset-status', 'Module is not responding, retrying...', true);
      }
    }

    async function poll() {
      if (!await update()) setTimeout(poll, 3000);
    }

    $('form').addEventListener('submit', async event => {
      event.preventDefault();
      show('status', 'Logging in...');
      try {
        const response = await post('/login', { password: $('password').value });
        if (response.ok) {
          if (location.pathname === '/login') location.replace('/');
          else location.reload();
          return;
        }
        $('password').value = '';
        $('password').focus();
        if (response.status === 401) show('status', 'Wrong password.', true);
        else if (response.status === 429) update();
        else show('status', 'Could not log in, error ' + response.status + '.', true);
      } catch (e) {
        show('status', 'Module is not responding.', true);
      }
    });

    $('forgot').addEventListener('click', () => {
      $('reset').hidden = !$('reset').hidden;
      $('forgot').setAttribute('aria-expanded', !$('reset').hidden);
    });

    $('start').addEventListener('click', async () => {
      try {
        const response = await post('/login/reset', {});
        if (response.ok) update();
        else show('reset-status', await response.text(), true);
      } catch (e) {
        show('reset-status', 'Module is not responding.', true);
      }
    });

    poll();
  </script>
</body>
</html>
)rawliteral";

// Set, change or remove the password, served at /password.
static const char PASSWORD_PAGE_HTML[] = R"rawliteral(<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Login Password</title>
  <link rel="icon" href="data:,">
  <style>
    /* Same styling as ControlPage.h */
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
    p { margin-top: 0.5rem; }
    ol { margin: 0.75rem 0 0 1.25rem; }
    li { margin-top: 0.4rem; }
    .muted, .status { color: #8dbcab; font-size: 0.9rem; }
    .status { min-height: 1.4em; }
    .status.error { color: #ff9090; }
    label { display: block; margin: 1.25rem 0 0.4rem; font-weight: 600; }

    input, button {
      width: 100%;
      min-height: 44px;
      padding: 0.5rem 0.75rem;
      border: 1px solid #27705e;
      border-radius: 4px;
      background: #0f2529;
      color: inherit;
      font: inherit;
    }

    button { margin-top: 1rem; cursor: pointer; }
    button:hover { background: #15363a; }
    button.main { background: #00d98b; border-color: #00d98b; color: #04140e; font-weight: 600; }
    button.main:hover { background: #2be6a2; }
    button.link { border-color: transparent; background: none; color: #6ee7bf; text-decoration: underline; }
    button:disabled { opacity: 0.45; cursor: default; }
    button:focus-visible, input:focus-visible, a:focus-visible { outline: 2px solid #fff; outline-offset: 2px; }
    a { color: #6ee7bf; }
    footer { max-width: 460px; margin: 1rem auto 0; text-align: center; }
    footer a { display: inline-block; padding: 0.5rem 0; }
  </style>
</head>
<body>
  <main>
    <h1>Login Password</h1>
    <p id="state" class="muted"></p>

    <form id="form">
      <input type="text" name="username" value="admin" autocomplete="username" hidden>
      <div id="current-row" hidden>
        <label for="current">Current password</label>
        <input type="password" id="current" autocomplete="current-password">
      </div>
      <label for="new">New password</label>
      <input type="password" id="new" autocomplete="new-password" minlength="8" maxlength="64">
      <label for="confirm">Confirm new password</label>
      <input type="password" id="confirm" autocomplete="new-password" maxlength="64">
      <p class="muted">8 to 64 characters. Other browsers are logged out, and integrations such as Home Assistant need the new password.</p>
      <button type="submit" class="main">Save password</button>
    </form>
    <button type="button" id="remove" hidden>Turn off login</button>
    <button type="button" id="logout" hidden>Log out of this browser</button>
    <p id="status" class="status" role="status"></p>
  </main>

  <footer><a href="/">Back to control page</a></footer>

  <script>
    const $ = id => document.getElementById(id);

    function show(id, text, isError) {
      if ($(id).textContent !== text) $(id).textContent = text;
      $(id).classList.toggle('error', !!isError);
    }

    const post = (path, values) => fetch(path, { method: 'POST', body: new URLSearchParams(values), signal: AbortSignal.timeout(8000) });
    let enabled = false;

    async function load() {
      try {
        const response = await fetch('/login/status', { cache: 'no-store', signal: AbortSignal.timeout(5000) });
        if (!response.ok) throw new Error(response.status);
        enabled = (await response.json()).login;
        $('state').textContent = enabled ? 'A password is needed to use this module.' : 'No password is set, anyone on the network can use this module.';
        for (const id of ['current-row', 'remove', 'logout']) $(id).hidden = !enabled;
      } catch (e) {
        show('status', 'Module is not responding, reload the page.', true);
      }
    }

    async function change(values, message) {
      show('status', 'Saving...');
      try {
        const response = await post('/password', { current: $('current').value, ...values });
        if (response.status === 401) { location.reload(); return; }
        if (!response.ok) { show('status', await response.text(), true); return; }
        $('form').reset();
        await load();
        show('status', message);
      } catch (e) {
        show('status', 'Module is not responding.', true);
      }
    }

    $('form').addEventListener('submit', event => {
      event.preventDefault();
      if (enabled && !$('current').value) show('status', 'Enter the current password.', true);
      else if ($('new').value.length < 8) show('status', 'Use a password of 8 to 64 characters.', true);
      else if ($('new').value !== $('confirm').value) show('status', 'The new passwords do not match.', true);
      else change({ new: $('new').value }, 'Password saved.');
    });

    $('remove').addEventListener('click', () => {
      if (!$('current').value) show('status', 'Enter the current password.', true);
      else if (confirm('Turn off login? Anyone on the network will be able to use the module.')) change({ remove: 1 }, 'Login turned off.');
    });

    $('logout').addEventListener('click', async () => {
      try {
        const response = await post('/logout', {});
        if (!response.ok) throw new Error(response.status);
        location.replace('/');
      } catch (e) {
        show('status', 'Module is not responding.', true);
      }
    });

    load();
  </script>
</body>
</html>
)rawliteral";

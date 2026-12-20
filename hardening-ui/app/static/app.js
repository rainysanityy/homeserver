'use strict';
(function () {
  var $ = function (id) { return document.getElementById(id); };
  var state = { status: null, filter: 'offen', query: '', open: {}, timer: null };

  var LABEL = { ok: 'Erfüllt', fail: 'Abweichung', warn: 'Hinweis', accepted: 'Akzeptiert', info: 'Info' };
  var ORDER = { fail: 0, warn: 1, accepted: 2, info: 3, ok: 4 };
  var ICON = {
    shield: '<path d="M12 3l8 3v6c0 4.5-3.2 7.900-8 9-4.800-1.100-8-4.500-8-9V6z"/>',
    ok: '<path d="M5 12.500l4.500 4.500L19 7.500"/>',
    fail: '<path d="M6 6l12 12M18 6L6 18"/>',
    warn: '<path d="M12 4l9 16H3z"/><path d="M12 10v4M12 17h.01"/>',
    accepted: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>',
    chev: '<path d="M6 9l6 6 6-6"/>'
  };

  function el(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text !== undefined && text !== null) n.textContent = text;
    return n;
  }
  function icon(name, cls) {
    var s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    s.setAttribute('viewBox', '0 0 24 24');
    s.setAttribute('aria-hidden', 'true');
    if (cls) s.setAttribute('class', cls);
    s.innerHTML = ICON[name];
    return s;
  }
  function api(path, body) {
    var opt = { credentials: 'same-origin', headers: {} };
    if (body !== undefined) {
      opt.method = 'POST';
      opt.headers['Content-Type'] = 'application/json';
      opt.headers['X-Requested-With'] = 'hui';
      opt.body = JSON.stringify(body);
    }
    return fetch(path, opt).then(function (res) {
      return res.json().catch(function () { return {}; }).then(function (data) {
        if (res.status === 401 && path !== '/api/login') { showLogin(); throw new Error('nicht angemeldet'); }
        if (!res.ok) throw new Error(data.error || ('Fehler ' + res.status));
        return data;
      });
    });
  }
  function ago(ts) {
    if (!ts) return 'unbekannt';
    var s = Math.max(0, Math.floor(Date.now() / 1000 - ts));
    if (s < 90) return 'gerade eben';
    if (s < 5400) return 'vor ' + Math.round(s / 60) + ' Minuten';
    if (s < 129600) return 'vor ' + Math.round(s / 3600) + ' Stunden';
    return 'vor ' + Math.round(s / 86400) + ' Tagen';
  }
  function when(ts) {
    return new Date(ts * 1000).toLocaleString('de-DE', { dateStyle: 'medium', timeStyle: 'short' });
  }

  // ---- Anmeldung ---------------------------------------------------------
  function showLogin() {
    clearInterval(state.timer);
    $('shell').hidden = true;
    $('login').hidden = false;
    $('pw').value = '';
    $('pw').focus();
  }
  $('login-form').addEventListener('submit', function (ev) {
    ev.preventDefault();
    $('login-error').textContent = '';
    api('/api/login', { password: $('pw').value }).then(start, function (err) {
      $('login-error').textContent = err.message;
      $('pw').select();
    });
  });
  $('logout').addEventListener('click', function () {
    api('/api/logout', {}).then(showLogin, showLogin);
  });

  // ---- Hell/Dunkel -------------------------------------------------------
  function applyTheme(t) { document.documentElement.setAttribute('data-theme', t); }
  var theme = 'light';
  try { theme = localStorage.getItem('hui-theme') || (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'); } catch (e) { /* ohne Speicher */ }
  applyTheme(theme);
  $('theme').addEventListener('click', function () {
    theme = theme === 'dark' ? 'light' : 'dark';
    applyTheme(theme);
    try { localStorage.setItem('hui-theme', theme); } catch (e) { /* ohne Speicher */ }
  });

  // ---- Seiten ------------------------------------------------------------
  function page() {
    var p = (location.hash || '#/haertung').replace('#/', '');
    return ['haertung', 'dienste', 'aktionen'].indexOf(p) >= 0 ? p : 'haertung';
  }
  function render() {
    var p = page();
    Array.prototype.forEach.call(document.querySelectorAll('.side a'), function (a) {
      var on = a.getAttribute('data-page') === p;
      a.classList.toggle('active', on);
      if (on) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
    });
    var c = $('content');
    c.textContent = '';
    if (p === 'aktionen') return renderActions(c);
    if (!state.status) { c.appendChild(el('p', 'empty', state.error || 'Status wird geladen ...')); return; }
    $('host').textContent = state.status.host || '';
    if (p === 'dienste') return renderServices(c);
    renderHardening(c);
  }

  function counts(checks) {
    var n = { ok: 0, fail: 0, warn: 0, accepted: 0, info: 0 };
    checks.forEach(function (k) { if (n[k.state] !== undefined) n[k.state]++; });
    return n;
  }

  function tile(cls, ic, num, lbl) {
    var t = el('div', 'tile ' + cls);
    t.appendChild(icon(ic));
    var b = el('div');
    b.appendChild(el('div', 'num', num));
    b.appendChild(el('div', 'lbl', lbl));
    t.appendChild(b);
    return t;
  }

  function renderHardening(c) {
    var st = state.status, checks = st.checks || [], n = counts(checks);
    var rated = n.ok + n.fail + n.warn;
    var pct = rated ? Math.floor(n.ok * 100 / rated) : 0;

    var h = el('h1', null, 'Härtung ');
    h.appendChild(el('code', null, st.host || ''));
    c.appendChild(h);
    c.appendChild(el('p', 'muted', 'Prüfungen nach BSI IT-Grundschutz (SYS.1.1, SYS.1.3, SYS.1.6), OpenSCAP-Ergebnis, Dienste und Backup'));

    if (Date.now() / 1000 - st.generated > 3600) {
      c.appendChild(el('div', 'banner', 'Der Status ist älter als eine Stunde (' + ago(st.generated) + '). Läuft der Sammeldienst? sudo systemctl status heimserver-status.timer'));
    }

    var tiles = el('div', 'tiles');
    tiles.appendChild(tile(n.fail ? 'fail' : (n.warn ? 'warn' : 'ok'), 'shield', pct + ' %', 'Prüfungen erfüllt'));
    tiles.appendChild(tile('ok', 'ok', String(n.ok), 'erfüllt'));
    tiles.appendChild(tile('fail', 'fail', String(n.fail), n.fail === 1 ? 'Abweichung' : 'Abweichungen'));
    tiles.appendChild(tile('warn', 'warn', String(n.warn), n.warn === 1 ? 'Hinweis' : 'Hinweise'));
    tiles.appendChild(tile('accepted', 'accepted', String(n.accepted), 'bewusst akzeptiert'));
    c.appendChild(tiles);
    c.appendChild(el('p', 'muted', 'Stand vom ' + when(st.generated) + ' (' + ago(st.generated) + '), Kernel ' + (st.kernel || '?')));

    var bar = el('div', 'bar');
    var seg = el('div', 'seg');
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', 'Filter');
    [['alle', 'Alle'], ['offen', 'Abweichungen & Hinweise'], ['akzeptiert', 'Akzeptiert']].forEach(function (f) {
      var b = el('button', null, f[1]);
      b.type = 'button';
      b.setAttribute('aria-pressed', String(state.filter === f[0]));
      b.addEventListener('click', function () { state.filter = f[0]; render(); });
      seg.appendChild(b);
    });
    bar.appendChild(seg);
    var q = el('input', 'search');
    q.type = 'search';
    q.placeholder = 'Prüfung, Bezug (z. B. SYS.1.3), Regel ...';
    q.setAttribute('aria-label', 'Prüfungen durchsuchen');
    q.value = state.query;
    q.addEventListener('input', function () { state.query = q.value; drawList(); });
    bar.appendChild(q);
    c.appendChild(bar);

    var list = el('div');
    c.appendChild(list);

    function drawList() {
      list.textContent = '';
      var needle = state.query.trim().toLowerCase();
      var shown = checks.filter(function (k) {
        if (state.filter === 'offen' && k.state !== 'fail' && k.state !== 'warn') return false;
        if (state.filter === 'akzeptiert' && k.state !== 'accepted') return false;
        if (!needle) return true;
        return [k.title, k.ref, k.detail, k.id, k.section].join(' ').toLowerCase().indexOf(needle) >= 0;
      });
      if (!shown.length) {
        list.appendChild(el('p', 'empty', state.filter === 'offen' && !needle ? 'Keine Abweichungen und keine Hinweise.' : 'Keine Prüfung passt zu dieser Auswahl.'));
        return;
      }
      var sections = [], bySection = {};
      shown.forEach(function (k) {
        if (!bySection[k.section]) { bySection[k.section] = []; sections.push(k.section); }
        bySection[k.section].push(k);
      });
      sections.forEach(function (name) {
        var items = bySection[name].slice().sort(function (a, b) { return ORDER[a.state] - ORDER[b.state]; });
        var sn = counts(items);
        var card = el('section', 'card');
        var head = el('div', 'card-head');
        head.appendChild(el('h3', null, name));
        if (sn.fail) head.appendChild(el('span', 'chip fail', sn.fail + (sn.fail === 1 ? ' Abweichung' : ' Abweichungen')));
        else if (sn.warn) head.appendChild(el('span', 'chip warn', sn.warn + (sn.warn === 1 ? ' Hinweis' : ' Hinweise')));
        else if (sn.ok) head.appendChild(el('span', 'chip ok', 'in Ordnung'));
        card.appendChild(head);
        items.forEach(function (k) { card.appendChild(row(k)); });
        list.appendChild(card);
      });
    }
    drawList();
  }

  function row(k) {
    var r = el('div', 'row' + (state.open[k.id] ? ' open' : ''));
    var head = el('button', 'row-head');
    head.type = 'button';
    head.setAttribute('aria-expanded', String(!!state.open[k.id]));
    head.appendChild(el('span', 'chip ' + k.state, LABEL[k.state] || k.state));
    var mid = el('span');
    mid.appendChild(el('div', 'row-title', k.title));
    if (k.detail) mid.appendChild(el('div', 'row-detail', k.detail));
    head.appendChild(mid);
    head.appendChild(k.ref ? el('span', 'ref', k.ref) : el('span'));
    head.appendChild(icon('chev', 'chev'));
    r.appendChild(head);
    var body = el('dl', 'row-body');
    body.hidden = !state.open[k.id];
    [['Warum', k.why], ['Beheben', k.fix], ['Kennung', k.id]].forEach(function (p) {
      if (!p[1]) return;
      body.appendChild(el('dt', null, p[0]));
      body.appendChild(el('dd', p[0] === 'Kennung' ? 'mono' : null, p[1]));
    });
    if (k.state === 'fail' || k.state === 'warn') {
      body.appendChild(el('dt', null, 'Bewusst akzeptieren'));
      body.appendChild(el('dd', null, 'Kennung in /etc/heimserver-hui.conf bei ACCEPTED eintragen und unter Aktionen den Status neu einlesen.'));
    }
    r.appendChild(body);
    head.addEventListener('click', function () {
      state.open[k.id] = !state.open[k.id];
      body.hidden = !state.open[k.id];
      r.classList.toggle('open', !!state.open[k.id]);
      head.setAttribute('aria-expanded', String(!!state.open[k.id]));
    });
    return r;
  }

  function renderServices(c) {
    c.appendChild(el('h1', null, 'Dienste'));
    c.appendChild(el('p', 'muted', 'Rootless Container, je Dienst ein eigener Benutzer'));
    var list = state.status.services || [];
    if (!list.length) { c.appendChild(el('p', 'empty', 'Noch keine Dienste eingerichtet: sudo ./install.sh services')); return; }
    list.forEach(function (s) {
      var card = el('section', 'card');
      var top = el('div', 'svc');
      var left = el('div');
      left.appendChild(el('h3', null, s.label));
      left.appendChild(el('div', 'svc-meta', 'Benutzer ' + s.user + ' · ' + s.unit + (s.port ? ' · Port ' + s.port : '')));
      top.appendChild(left);
      top.appendChild(el('span', 'chip ' + (s.active ? 'ok' : 'fail'), s.active ? 'läuft' : 'läuft nicht'));
      card.appendChild(top);
      if (s.containers && s.containers.length) {
        var t = el('table', 'ctable');
        var hr = el('tr');
        ['Container', 'Image', 'Zustand'].forEach(function (x) { hr.appendChild(el('th', null, x)); });
        var th = el('thead'); th.appendChild(hr); t.appendChild(th);
        var tb = el('tbody');
        s.containers.forEach(function (k) {
          var tr = el('tr');
          tr.appendChild(el('td', null, k.name));
          tr.appendChild(el('td', 'mono', k.image));
          tr.appendChild(el('td', null, k.status));
          tb.appendChild(tr);
        });
        t.appendChild(tb);
        card.appendChild(t);
      }
      c.appendChild(card);
    });
  }

  function renderActions(c) {
    c.appendChild(el('h1', null, 'Aktionen'));
    c.appendChild(el('p', 'muted', 'Fest vorgegebene Wartungsaufgaben. Die Oberfläche fordert sie nur an; ausgeführt werden sie von einem Dienst auf dem Server.'));
    var note = el('div', 'note', 'Änderungen an der Härtung selbst (Korrekturskript anwenden, Firewall, Benutzer) lassen sich hier bewusst nicht auslösen. Das geht nur per SSH mit sudo.');
    c.appendChild(note);
    var box = el('div');
    c.appendChild(box);
    box.appendChild(el('p', 'empty', 'Wird geladen ...'));
    api('/api/actions').then(function (data) {
      box.textContent = '';
      var busy = false;
      data.actions.forEach(function (a) {
        var res = a.result || {};
        var running = a.pending || res.running;
        if (running) busy = true;
        var card = el('section', 'card');
        var g = el('div', 'action');
        var left = el('div');
        left.appendChild(el('h3', null, a.label));
        var meta = 'noch nie ausgeführt';
        if (running) meta = 'läuft gerade ...';
        else if (res.finished) meta = 'zuletzt ' + when(res.finished) + ' (' + ago(res.finished) + '), Rückgabewert ' + res.rc;
        left.appendChild(el('div', 'svc-meta', meta));
        g.appendChild(left);
        var b = el('button', 'btn outline', running ? 'Läuft ...' : 'Starten');
        b.type = 'button';
        b.disabled = !!running;
        b.addEventListener('click', function () {
          b.disabled = true;
          b.textContent = 'Angefordert ...';
          api('/api/action', { name: a.name }).then(function () { setTimeout(render, 1500); }, function (err) {
            b.disabled = false;
            b.textContent = 'Starten';
            left.appendChild(el('div', 'error-text', err.message));
          });
        });
        g.appendChild(b);
        if (res.output && !running) g.appendChild(el('pre', 'out', res.output));
        card.appendChild(g);
        box.appendChild(card);
      });
      if (busy && page() === 'aktionen') setTimeout(function () { if (page() === 'aktionen') { load(); render(); } }, 5000);
    }, function (err) {
      box.textContent = '';
      box.appendChild(el('p', 'empty', err.message));
    });
  }

  function load() {
    return api('/api/status').then(function (s) { state.status = s; state.error = null; }, function (err) {
      state.error = err.message;
    });
  }
  function start() {
    $('login').hidden = true;
    $('shell').hidden = false;
    load().then(render);
    clearInterval(state.timer);
    state.timer = setInterval(function () {
      if (document.hidden) return;
      load().then(function () { if (page() !== 'aktionen' && !document.querySelector('.search:focus')) render(); });
    }, 60000);
  }
  window.addEventListener('hashchange', render);

  api('/api/session').then(function (s) {
    if (s.authenticated) start(); else showLogin();
  }, showLogin);
})();

/* 101 Hub Anti-Cheat
   Developed by Black Demon
   https://github.com/blackdemon101/101hub-fivem-ac
   Copyright (c) 2026 101 Hub | Licensed under MIT */

(function () {
  'use strict';

  var resourceName = typeof GetParentResourceName === 'function'
    ? GetParentResourceName()
    : '101hub-fivem-ac';

  var state = {
    data: null,
    bans: [],
    visible: false,
    frozen: {},
    activeTab: 'players'
  };

  /* ---------------------------------------------------------------------- */
  /* NUI bridge                                                             */
  /* ---------------------------------------------------------------------- */

  function post(endpoint, body) {
    return fetch('https://' + resourceName + '/' + endpoint, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json; charset=UTF-8' },
      body: JSON.stringify(body || {})
    }).catch(function () {
      /* The resource stopped; nothing useful to do here. */
    });
  }

  function toast(message, kind) {
    var host = document.getElementById('toasts');
    var node = document.createElement('div');
    node.className = 'toast ' + (kind || '');
    node.textContent = message;
    host.appendChild(node);
    setTimeout(function () {
      if (node.parentNode) node.parentNode.removeChild(node);
    }, 4200);
  }

  /* ---------------------------------------------------------------------- */
  /* Rendering helpers                                                      */
  /* ---------------------------------------------------------------------- */

  function el(id) {
    return document.getElementById(id);
  }

  function scoreClass(score) {
    if (score >= 85) return 's3';
    if (score >= 50) return 's2';
    if (score >= 20) return 's1';
    return 's0';
  }

  function escapeHtml(value) {
    return String(value === undefined || value === null ? '' : value)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function formatUptime(seconds) {
    var total = Math.max(0, Math.floor(seconds || 0));
    var hours = Math.floor(total / 3600);
    var minutes = Math.floor((total % 3600) / 60);
    if (hours > 0) return hours + 'h ' + minutes + 'm';
    return minutes + 'm';
  }

  function formatTime(timestamp) {
    if (!timestamp) return '-';
    var date = new Date(timestamp);
    return date.toLocaleTimeString();
  }

  /* ---------------------------------------------------------------------- */
  /* Panels                                                                 */
  /* ---------------------------------------------------------------------- */

  function renderPlayers(payload) {
    var body = el('players-body');
    var players = payload.players || [];

    if (players.length === 0) {
      body.innerHTML = '<tr><td colspan="7" class="empty">No players online.</td></tr>';
      return;
    }

    var html = '';
    players.forEach(function (player) {
      var badges = '';
      if (player.calibrating) badges += '<span class="badge">calibrating</span>';
      if (player.bypassed) badges += '<span class="badge hot">bypass</span>';
      if (player.violations > 0) badges += '<span class="badge">' + player.violations + ' hits</span>';
      if (!badges) badges = '<span class="badge">clean</span>';

      html += '<tr>'
        + '<td class="mono">' + player.id + '</td>'
        + '<td>' + escapeHtml(player.name) + '</td>'
        + '<td class="mono">' + player.ping + 'ms</td>'
        + '<td><span class="score ' + scoreClass(player.score) + '">' + player.score + '</span></td>'
        + '<td>' + badges + '</td>'
        + '<td class="mono">' + escapeHtml((player.license || '').substring(0, 22)) + '</td>'
        + '<td><div class="actions">'
        + '<button class="btn tiny ghost" data-action="screenshot" data-target="' + player.id + '">Shot</button>'
        + '<button class="btn tiny ghost" data-action="spectate" data-target="' + player.id + '">Spectate</button>'
        + '<button class="btn tiny ghost" data-action="freeze" data-target="' + player.id + '">Freeze</button>'
        + '<button class="btn tiny ghost" data-action="kick" data-target="' + player.id + '">Kick</button>'
        + '<button class="btn tiny danger-ghost" data-action="ban" data-target="' + player.id + '" data-duration="' + 3600 + '">1h</button>'
        + '<button class="btn tiny danger-ghost" data-action="ban" data-target="' + player.id + '" data-duration="' + 86400 + '">24h</button>'
        + '<button class="btn tiny danger-ghost" data-action="ban" data-target="' + player.id + '" data-duration="0">Perm</button>'
        + '</div></td>'
        + '</tr>';
    });

    body.innerHTML = html;
  }

  function renderFeed(payload) {
    var list = el('feed-list');
    var feed = payload.feed || [];

    el('feed-count').textContent = feed.length + ' events';

    if (feed.length === 0) {
      list.innerHTML = '<li class="empty">No violations recorded yet.</li>';
      return;
    }

    var html = '';
    feed.forEach(function (entry) {
      html += '<li class="' + escapeHtml(entry.severity || 'minor') + '">'
        + '<div class="cat">' + escapeHtml(entry.category) + '</div>'
        + '<div class="who"><strong>' + escapeHtml(entry.name) + ' [' + entry.src + ']</strong>'
        + '<span>' + formatTime(entry.at) + ' &middot; ' + escapeHtml(entry.detail || '') + '</span></div>'
        + '<div class="delta">+' + entry.points + ' &rarr; ' + entry.score + '</div>'
        + '</li>';
    });

    list.innerHTML = html;
  }

  function renderStatus(payload) {
    var layers = payload.layers || [];
    var html = '';
    layers.forEach(function (layer) {
      html += '<div class="layer ' + (layer.ok ? 'ok' : 'err') + '">'
        + '<span class="pip"></span>'
        + '<span>' + escapeHtml(layer.name) + '</span>'
        + '<span class="detail">' + escapeHtml(layer.detail || '') + '</span>'
        + '</div>';
    });
    el('layers').innerHTML = html;

    var active = layers.filter(function (layer) { return layer.ok; }).length;
    el('status-summary').textContent = active + '/' + layers.length + ' layers active';

    var status = payload.status || {};
    el('watchdog-info').textContent =
      'challenges : ' + (status.watchdog ? status.watchdog.challenges : 0) + '\n'
      + 'passed     : ' + (status.watchdog ? status.watchdog.passed : 0) + '\n'
      + 'failed     : ' + (status.watchdog ? status.watchdog.failed : 0) + '\n'
      + 'active     : ' + (status.watchdog ? status.watchdog.active : 0);

    el('transport-info').textContent =
      'accepted   : ' + (status.transport ? status.transport.accepted : 0) + '\n'
      + 'rejected   : ' + (status.transport ? status.transport.rejected : 0) + '\n'
      + 'sessions   : ' + (status.transport ? status.transport.sessions : 0);

    el('evidence-info').textContent =
      'enabled    : ' + (status.evidence ? status.evidence.enabled : false) + '\n'
      + 'embeds     : ' + (status.evidence ? status.evidence.sent : 0) + '\n'
      + 'uploads    : ' + (status.evidence ? status.evidence.uploaded : 0) + '\n'
      + 'failed     : ' + (status.evidence ? status.evidence.failed : 0);

    var violations = status.violations || 0;
    var kicks = status.kicks || 0;
    var bans = status.bans || 0;
    el('evidence-info').textContent += '\n\nviolations : ' + violations + '\nkicks      : ' + kicks + '\nbans       : ' + bans;
  }

  function renderBans(rows) {
    var body = el('bans-body');
    state.bans = rows || [];

    if (state.bans.length === 0) {
      body.innerHTML = '<tr><td colspan="7" class="empty">No bans matched.</td></tr>';
      return;
    }

    var html = '';
    state.bans.forEach(function (ban) {
      html += '<tr>'
        + '<td class="mono">' + escapeHtml(ban.ban_id) + '</td>'
        + '<td>' + escapeHtml(ban.player_name || '-') + '</td>'
        + '<td class="mono">' + escapeHtml(ban.violation_category || '-') + '</td>'
        + '<td><span class="score ' + scoreClass(ban.confidence_score) + '">' + (ban.confidence_score || 0) + '</span></td>'
        + '<td>' + escapeHtml((ban.ban_reason || '').substring(0, 60)) + '</td>'
        + '<td class="mono">' + escapeHtml(ban.banned_by || 'AC') + '</td>'
        + '<td><button class="btn tiny danger-ghost" data-action="unban" data-banid="' + escapeHtml(ban.ban_id) + '">Unban</button></td>'
        + '</tr>';
    });

    body.innerHTML = html;
  }

  function renderHeader(payload) {
    var status = payload.status || {};
    el('stat-players').textContent = payload.totalPlayers || 0;
    el('stat-bans').textContent = status.bansTotal || 0;
    el('stat-violations').textContent = status.violations || 0;
    el('stat-uptime').textContent = formatUptime(status.uptimeSeconds);
    el('stat-transport').textContent = status.transport ? status.transport.accepted : 0;
  }

  function renderLocal(local) {
    if (!local) return;
    el('local-info').textContent =
      'session    : ' + (local.ready ? 'established' : 'pending') + '\n'
      + 'spectating : ' + (local.spectating ? 'yes' : 'no') + '\n'
      + 'frozen     : ' + (local.frozen ? 'yes' : 'no') + '\n'
      + 'position   : ' + (local.physics && local.physics.position ? local.physics.position : '-') + '\n\n'
      + 'counters   : A ' + (local.counters.a || 0)
      + ' / B ' + (local.counters.b || 0)
      + ' / C ' + (local.counters.c || 0)
      + ' / D ' + (local.counters.d || 0) + '\n'
      + 'nui worker : ' + (local.counters.nui ? 'running' : 'not seen') + '\n'
      + 'findings   : ' + ((local.findings && local.findings.length) || 0);
  }

  /* ---------------------------------------------------------------------- */
  /* Actions                                                                */
  /* ---------------------------------------------------------------------- */

  function runAction(button) {
    var action = button.getAttribute('data-action');
    var target = parseInt(button.getAttribute('data-target'), 10);

    if (action === 'unban') {
      post('action', { action: 'unban', banId: button.getAttribute('data-banid') });
      return;
    }

    if (action === 'freeze') {
      var frozen = !!state.frozen[target];
      state.frozen[target] = !frozen;
      post('action', { action: frozen ? 'unfreeze' : 'freeze', target: target });
      return;
    }

    if (action === 'ban') {
      var duration = parseInt(button.getAttribute('data-duration'), 10);
      var label = duration === 0 ? 'permanently' : ('for ' + (duration / 3600) + 'h');
      if (!window.confirm('Ban player ' + target + ' ' + label + '?')) {
        return;
      }
      post('action', { action: 'ban', target: target, duration: duration, reason: 'Dashboard ban by admin' });
      return;
    }

    if (action === 'kick') {
      if (!window.confirm('Kick player ' + target + '?')) return;
      post('action', { action: 'kick', target: target, reason: 'Dashboard kick' });
      return;
    }

    post('action', { action: action, target: target });
  }

  /* ---------------------------------------------------------------------- */
  /* Tabs                                                                   */
  /* ---------------------------------------------------------------------- */

  function showTab(name) {
    state.activeTab = name;
    document.querySelectorAll('.tab').forEach(function (tab) {
      tab.classList.toggle('active', tab.getAttribute('data-panel') === name);
    });
    document.querySelectorAll('.panel').forEach(function (panel) {
      panel.classList.toggle('active', panel.id === 'panel-' + name);
    });

    if (name === 'bans') {
      post('requestBans', { search: el('ban-search').value });
    }
  }

  /* ---------------------------------------------------------------------- */
  /* Visibility                                                             */
  /* ---------------------------------------------------------------------- */

  function setVisible(visible) {
    state.visible = visible;
    el('app').classList.toggle('hidden', !visible);
    if (visible) {
      post('localState', {});
    }
  }

  /* ---------------------------------------------------------------------- */
  /* Message handling                                                       */
  /* ---------------------------------------------------------------------- */

  window.addEventListener('message', function (event) {
    var payload = event.data || {};

    switch (payload.action) {
      case 'visibility':
        setVisible(!!(payload.data && payload.data.open));
        break;

      case 'data':
        state.data = payload.data;
        renderHeader(payload.data);
        renderPlayers(payload.data);
        renderFeed(payload.data);
        renderStatus(payload.data);
        if (state.activeTab === 'bans') {
          post('requestBans', { search: el('ban-search').value });
        }
        break;

      case 'bans':
        renderBans(payload.data);
        break;

      case 'screenshot':
        if (payload.data && payload.data.url) {
          el('shot-title').textContent = 'Screenshot of player ' + payload.data.src;
          el('shot-img').src = payload.data.url;
          el('shotmodal').classList.remove('hidden');
        }
        break;

      case 'toast':
        toast(payload.data && payload.data.message ? payload.data.message : 'Done',
          payload.data && payload.data.kind);
        break;

      case 'banCard':
        showBanCard(payload.data || {});
        break;

      case 'localState':
        renderLocal(payload.data);
        break;

      default:
        break;
    }
  });

  function showBanCard(card) {
    el('bc-id').textContent = card.banId || '-';
    el('bc-reason').textContent = card.reason || '-';
    el('bc-expires').textContent = card.permanent ? 'permanent' : (card.expires || '-');
    el('bc-appeal').textContent = card.appeal || '-';
    el('bancard').classList.remove('hidden');
  }

  /* ---------------------------------------------------------------------- */
  /* Wiring                                                                 */
  /* ---------------------------------------------------------------------- */

  document.addEventListener('click', function (event) {
    var button = event.target.closest('button');
    if (!button) return;

    if (button.id === 'btn-close') {
      post('close', {});
      setVisible(false);
      return;
    }
    if (button.id === 'btn-refresh') {
      post('refresh', {});
      return;
    }
    if (button.id === 'btn-search') {
      post('requestBans', { search: el('ban-search').value });
      return;
    }
    if (button.id === 'btn-export') {
      exportBans();
      return;
    }
    if (button.id === 'shot-close') {
      el('shotmodal').classList.add('hidden');
      return;
    }
    if (button.classList.contains('tab')) {
      showTab(button.getAttribute('data-panel'));
      return;
    }
    if (button.hasAttribute('data-action')) {
      runAction(button);
    }
  });

  document.addEventListener('keyup', function (event) {
    if (event.key === 'Escape') {
      el('shotmodal').classList.add('hidden');
      if (!el('app').classList.contains('hidden')) {
        post('close', {});
        setVisible(false);
      }
    }
  });

  el('ban-search').addEventListener('keydown', function (event) {
    if (event.key === 'Enter') {
      post('requestBans', { search: el('ban-search').value });
    }
  });

  function exportBans() {
    if (!state.bans || state.bans.length === 0) {
      toast('Nothing to export. Run a search first.', 'error');
      return;
    }
    var blob = new Blob([JSON.stringify(state.bans, null, 2)], { type: 'application/json' });
    var url = URL.createObjectURL(blob);
    var link = document.createElement('a');
    link.href = url;
    link.download = '101hub-bans.json';
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    setTimeout(function () { URL.revokeObjectURL(url); }, 2000);
    toast('Exported ' + state.bans.length + ' bans.', 'info');
  }

  /* ---------------------------------------------------------------------- */
  /* NUI Web Worker (watchdog counter D)                                     */
  /* ---------------------------------------------------------------------- */

  var lastWorkerValue = 0;

  try {
    var worker = new Worker('worker.js');
    worker.onmessage = function (event) {
      if (event.data && event.data.type === 'counter') {
        lastWorkerValue = event.data.d;
      }
    };
  } catch (error) {
    /* A blocked worker means counter D stays at 0; the client reports
       nui = 0 and the server skips only that single check. */
    lastWorkerValue = 0;
  }

  setInterval(function () {
    if (lastWorkerValue > 0) {
      post('watchdogTick', { d: lastWorkerValue });
    }
  }, 2000);

  setInterval(function () {
    if (state.visible) {
      post('localState', {});
    }
  }, 5000);

  /* Ask the client for its current state once the page is alive. */
  setTimeout(function () { post('localState', {}); }, 500);
})();

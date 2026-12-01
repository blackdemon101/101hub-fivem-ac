/* 101 Hub Anti-Cheat
   Developed by Black Demon
   https://github.com/blackdemon101/101hub-fivem-ac
   Copyright (c) 2026 101 Hub | Licensed under MIT

   Watchdog counter D.

   A dedicated Web Worker runs on its own event loop, independent of the NUI
   page's main thread and of every Lua thread. A cheat that suspends a Lua
   CreateThread leaves this counter running, and vice versa: suspending the
   worker's timer leaves the Lua counters ahead. Because the server's challenge
   response mixes all four counters under server-chosen random seeds, the
   mismatch is visible and cannot be faked without replicating the whole thing.
*/

var counter = 0;

setInterval(function () {
  counter += 1;
  self.postMessage({ type: 'counter', d: counter, at: Date.now() });
}, 500);

/* Answer an immediate probe without waiting for the next tick. */
self.onmessage = function (event) {
  if (event.data && event.data.type === 'probe') {
    self.postMessage({ type: 'counter', d: counter, at: Date.now() });
  }
};

/* Announce readiness so the page can distinguish "worker alive" from
   "worker never started". */
self.postMessage({ type: 'ready', d: counter, at: Date.now() });

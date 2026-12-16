"use strict";

const el = id => document.getElementById(id);
const gamePath = location.pathname.match(/^\/games\/([a-f0-9]{32})\/?$/i);
const playPath = location.pathname.match(/^\/play\/([a-f0-9]{64})\/?$/i);
// Kai encodes at least 49 bytes as base32. The editor accepts up to 1024 characters.
const teamPath = location.pathname.match(/^\/join\/(kai8[a-z2-7]{79,1020})\/?$/);
const endpoint = playPath ? `/api/v1/play/${playPath[1]}`
  : gamePath ? `/api/v1/games/${gamePath[1]}` : null;
const platform = navigator.platform || navigator.userAgentData?.platform || "";
const target = el("target");
target.value = /Win/i.test(platform) ? "windows_x86_64"
  : /Mac/i.test(platform) ? "darwin_arm64"
  : /Linux.*(x86_64|amd64)/i.test(platform) ? "linux_x86_64" : "";
const hexId = /^[a-f0-9]{32}$/i;
let current;
let busy = false;
let expiry;
let guestKey;

function text(id, value) {
  el(id).textContent = value;
}

function message(status) {
  if (status === 429) return "Too many requests. Wait a moment and retry.";
  if (status === 409) return "The match is full or joining has closed. Keep your build and retry.";
  if (playPath && [403, 404, 410].includes(status)) {
    return "The host stopped advertising, the link expired or it was revoked. " +
      "Keep your build and retry, or ask the host for a new invite.";
  }
  if (status === 404) return "No public game is available at this link.";
  return "Could not check availability. Check your connection and retry.";
}

async function request(path, data) {
  const options = { cache: "no-store", credentials: "omit", redirect: "error" };
  if (data) {
    options.method = "POST";
    options.headers = { "Content-Type": "application/json" };
    options.body = JSON.stringify(data);
  }
  const response = await fetch(path, options);
  if (!response.ok) throw new Error(message(response.status));
  return response.json();
}

function artifact(game) {
  return game.artifacts.find(a => a.target === target.value && Number.isSafeInteger(a.size)
    && a.size > 0 && /^[a-f0-9]{64}$/i.test(a.digest) && a.entry);
}

function unavailable(game) {
  if (playPath) {
    if (game.active !== true) return message(410);
    if (game.guests_allowed !== true) {
      return "The host disabled anonymous guests. This page issues guest codes only. " +
        "Ask the host to allow guests and retry, or open the public release to play separately.";
    }
    if (!game.joining_open) return "The host closed joining. Keep your build and retry.";
    if (!(game.max_players > game.current_players)) return message(409);
  }
  if (!target.value) return "Select your platform to check for a compatible build.";
  return artifact(game) ? "" : "This release has no build for the selected platform.";
}

function filename(game) {
  return `mirai-${game.game_id}-${game.release_id}-${target.value}.mrel`;
}

function show(game) {
  const file = artifact(game);
  const reason = unavailable(game);
  el("details").hidden = false;
  text("game", game.game_id);
  text("name", game.name || file?.entry.replace(/\.exe$/i, "") || "Mirai game");
  text("publisher", game.publisher);
  text("version", game.release_id);
  if (playPath) {
    el("match").hidden = false;
    const seats = Math.max(0, game.max_players - game.current_players);
    text("host", game.guests_allowed === true ? "Guests allowed" : "Account-only match");
    text("policy", game.active ? `Host advertising · ${seats} of ${game.max_players} seats open`
      + (game.guests_allowed === true ? " · Play without an account" : "") : "Host offline");
    el("publicGame").href = "/games/" + game.game_id;
    const hints = game.route_hints || {};
    const routes = [hints.has_ipv4 && "IPv4", hints.has_ipv6 && "IPv6",
      hints.has_mapped && "mapped port"].filter(Boolean);
    text("routes", routes.length ? "Reported routes · " + routes.join(", ") : "No route hints");
  }
  el("guest").hidden = !playPath || !!reason;
  el("download").hidden = !!reason;
  text("download", playPath ? "Download and copy code" : "Download game");
  el("renew").hidden = !playPath || !!reason;
  el("retry").hidden = !playPath && !reason;
  el("install").hidden = !file || !!reason;
  el("paste").hidden = !playPath;
  text("status", reason);
  text("size", file ? `Download · ${file.size.toLocaleString()} bytes` : "");
  if (file) {
    text("entry", file.entry);
    text("digest", file.digest);
    text("command", "b3sum " + filename(game));
  }
}

function clearCode() {
  clearTimeout(expiry);
  el("admission").hidden = true;
  el("code").value = "";
  text("copied", "");
}

async function copyCode() {
  const join_code = el("code").value;
  if (!join_code) return;
  try {
    await navigator.clipboard.writeText(join_code);
    text("copied", "Code copied. Paste it in the game before it expires.");
  } catch {
    el("code").select();
    text("copied", "Copy the selected code manually and paste it in the game.");
  }
}

async function join(game) {
  const name = el("nickname").value.trim() || "Guest";
  if (new TextEncoder().encode(name).length > 128 || /[\x00-\x1f\x7f]/.test(name)) {
    throw new Error("Use a shorter guest name without control characters.");
  }
  // Browser admission is temporary. The native guest rechecks using its own identity.
  guestKey ??= Array.from(crypto.getRandomValues(new Uint8Array(32)),
    byte => byte.toString(16).padStart(2, "0")).join("");
  const result = await request(`${endpoint}/join`, {
    guest_name: name, guest_key: guestKey, client_routes: []
  });
  const remaining = result.expires_at * 1000 - Date.now();
  if (!result.join_code || result.game_id !== game.game_id ||
      result.release_id !== game.release_id || !(remaining > 0)) {
    throw new Error("The match changed or the code expired. Retry for a fresh code.");
  }
  el("code").value = result.join_code;
  el("admission").hidden = false;
  expiry = setTimeout(() => {
    clearCode();
    text("status", "The code expired. Use Get code only to keep the installed version.");
  }, remaining);
  void copyCode();
}

function download(game) {
  const link = document.createElement("a");
  link.href = `/api/v1/games/${game.game_id}/releases/${game.release_id}/artifacts/${target.value}`;
  link.download = filename(game);
  link.referrerPolicy = "no-referrer";
  link.click();
}

async function refresh(action = "check") {
  if (busy || !endpoint) return;
  busy = true;
  clearCode();
  const controls = [target, el("download"), el("renew"), el("retry")];
  for (const control of controls) control.disabled = true;
  text("status", "Checking availability…");
  try {
    const game = await request(endpoint);
    if (!hexId.test(game.game_id) || !hexId.test(game.release_id) ||
        !Array.isArray(game.artifacts) || !game.publisher ||
        (gamePath && game.game_id !== gamePath[1].toLowerCase())) {
      throw new Error(message(404));
    }
    const changed = current && (current.game_id !== game.game_id ||
      current.release_id !== game.release_id);
    current = game;
    show(game);
    if (unavailable(game) || action === "check") return;
    if (changed) {
      text("status", "The version changed. Check the new release before continuing.");
      return;
    }
    if (playPath) await join(game);
    if (action === "download") download(game);
  } catch (error) {
    current = null;
    el("details").hidden = el("install").hidden = true;
    el("download").hidden = el("renew").hidden = true;
    el("retry").hidden = false;
    text("status", error instanceof TypeError ? message(0) : error.message);
  } finally {
    for (const control of controls) control.disabled = false;
    busy = false;
  }
}

el("retry").onclick = () => refresh();
el("renew").onclick = () => refresh("code");
el("download").onclick = () => refresh("download");
el("copy").onclick = copyCode;
target.onchange = () => { if (current) show(current); };
const home = location.pathname === "/";
el("home").hidden = !home;
if (home || /^\/games\/?$/.test(location.pathname)) {
  if (!home) {
    text("kind", "Mirai Games");
    text("name", "Find a shared game");
  }
  el("lookup").hidden = false;
  el("lookup").onsubmit = event => {
    event.preventDefault();
    location.assign("/games/" + el("gameId").value.toLowerCase());
  };
} else if (teamPath) {
  text("kind", "Kai · Team invitation");
  text("name", "Join an organization");
  el("invite").value = teamPath[1];
  el("team").hidden = false;
} else if (endpoint) {
  text("kind", playPath ? "Match invitation" : "Latest public release");
  text("name", playPath ? "Join a game" : "Shared game");
  void refresh();
} else {
  text("name", "Incomplete or invalid link");
  text("status", "Ask the sender for the full game or invitation link.");
}

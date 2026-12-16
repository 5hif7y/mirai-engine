"use strict";

(() => {
  if (location.pathname !== "/") return;
  const byId = id => document.getElementById(id);
  const upgrade = byId("upgrade");
  const panel = byId("billing");
  const connect = byId("connect");
  const code = byId("billing-code");
  const choose = byId("choose");
  const org = byId("organization");
  const checkout = byId("checkout");
  const status = byId("billing-status");
  let ticket = "";
  let pending;

  function reset(message = "") {
    pending?.abort();
    pending = undefined;
    ticket = code.value = "";
    org.replaceChildren();
    connect.hidden = choose.hidden = checkout.disabled = true;
    status.textContent = message;
  }

  function close() {
    reset();
    panel.hidden = true;
    upgrade.hidden = false;
    upgrade.setAttribute("aria-expanded", "false");
  }

  async function submit(action, body, show) {
    if (pending) return;
    reset(action === "login" ? "Checking your Kai account…" : "Opening Polar…");
    const request = pending = new AbortController();
    try {
      const response = await fetch("/api/v1/billing/" + action, {
        method: "POST", headers: {"X-Kai-Billing": "1"}, body,
        cache: "no-store", credentials: "omit", redirect: "error", signal: request.signal
      });
      if (!response.ok) throw response.status;
      const result = await response.json();
      if (pending === request) show(result);
    } catch (error) {
      if (pending !== request) return;
      const messages = {
        400: "Check the code and try again.",
        403: "Authorization failed or expired. Copy a fresh code from an approved device.",
        409: "This organization already has Kai Pro. No payment is needed.",
        429: "Too many attempts. Wait a few minutes, then copy a fresh code."
      };
      reset(messages[error] || "Checkout is unavailable. Try again later with a fresh code.");
      connect.hidden = error === 409;
      if (!connect.hidden) code.focus();
    } finally {
      if (pending === request) pending = undefined;
    }
  }

  let polarOrigin;

  function organizations(result) {
    if (!/^[a-f0-9]{64}$/.test(result.ticket) || !Array.isArray(result.orgs)) throw 503;
    polarOrigin = result.sandbox === true ? "https://sandbox.polar.sh" : "https://polar.sh";
    if (!result.orgs.length) {
      reset("You need to be an organization admin to upgrade. No eligible organizations found.");
      return;
    }
    org.add(new Option("Select an organization", ""));
    for (const item of result.orgs) {
      if (!/^[a-f0-9]{32}$/.test(item.id) || typeof item.pro !== "boolean") throw 503;
      const label = item.name + " · " + item.id.slice(0, 8) + (item.pro ? " · Already Pro" : "");
      const option = new Option(label, item.id);
      option.disabled = item.pro;
      org.add(option);
    }
    const active = result.orgs.every(item => item.pro);
    ticket = active ? "" : result.ticket;
    status.textContent = active ? "All your organizations already have Kai Pro." : "";
    choose.hidden = false;
    if (active) org.remove(0);
    byId("price").hidden = checkout.hidden = active;
    checkout.textContent = result.sandbox ? "Continue to Polar Sandbox" : "Continue to Polar";
    org.focus();
  }

  close();
  window.addEventListener("pagehide", close);
  upgrade.onclick = () => {
    upgrade.hidden = true;
    upgrade.setAttribute("aria-expanded", "true");
    panel.hidden = connect.hidden = false;
    code.focus();
  };
  byId("billing-close").onclick = () => { close(); upgrade.focus(); };
  connect.onsubmit = event => {
    event.preventDefault();
    if (code.validity.valid) submit("login", code.value, organizations);
  };
  org.onchange = () => {
    checkout.disabled = !ticket || !org.value || org.selectedOptions[0].disabled;
  };
  choose.onsubmit = event => {
    event.preventDefault();
    if (!ticket || checkout.disabled) return;
    submit("checkout", ticket + org.value, result => {
      const url = new URL(result.url);
      if (url.origin !== polarOrigin || url.username || url.password) throw 503;
      location.assign(url.href);
    });
  };
})();

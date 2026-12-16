"""Check the public landing contract and exercise the routes without a live hub."""

from pathlib import Path
import re
import shutil
import subprocess

import pytest


WEB = Path(__file__).resolve().parents[2] / "web"
HTML = (WEB / "index.html").read_text()
JS = (WEB / "play.js").read_text()
CADDY = (WEB / "Caddyfile.example").read_text()


def section_text(section_id):
    section = HTML.split(f'<section id="{section_id}">', 1)[1].split("</section>", 1)[0]
    return " ".join(re.sub(r"<[^>]+>", " ", section).split())


def test_kai_plans():
    assert 'href="#plans"' in HTML and 'id="online"' in HTML
    plans = section_text("plans")
    assert "Kai Free vs Kai Pro" in plans
    assert "USD 12 per month for the whole organization" in plans
    assert "Gameplay uses direct UDP only on both plans" in plans
    rows = re.findall(r"<tr>(.*?)</tr>", HTML, re.S)
    cells = [re.findall(r"<t[hd][^>]*>(.*?)</t[hd]>", row, re.S) for row in rows]
    assert cells == [
        ["Per organization", "Kai Free", "Kai Pro"],
        ["Mirai engine, local projects and offline work", "Free", "Free"],
        ["Shared repository storage", "5 GiB", "100 GiB"],
        ["Game publishing, guest play links and friends", "Free", "Free"],
        ["Local derived data cache (DDC) and direct LAN/WAN peer DDC", "Free", "Free"],
        ["Persistent hosted DDC", "None", "20 GiB, with expiry"],
        ["Live editing", "Direct", "Direct or optional capped relay"],
    ]


def test_kai_terms_and_privacy():
    terms = section_text("terms")
    assert "One subscription covers all members of the organization" in terms
    assert "cancel in the Polar customer portal" in terms and "end of the billing period" in terms
    assert "payment fails, a grace period" in terms
    assert "new hosted DDC writes stop and disposable cache data expires first" in terms
    assert "always read and export your source history, even over quota" in terms
    privacy = section_text("privacy")
    assert "no email, password or legal name" in privacy
    assert "handle, display name, device Ed25519 public keys" in privacy
    assert "hashes of single-use recovery codes" in privacy
    assert "no guest data on the server after the session" in privacy
    assert "Payment details stay with Polar, the merchant of record" in privacy


def test_public_routes_and_private_codes():
    assert '/play.js' in HTML and '/styles.css' in HTML
    assert 'src="/mark.svg"' in HTML and 'href="/mark.svg"' in HTML
    assert "/mark.svg" in CADDY and (WEB / "mark.svg").is_file()
    assert '/api/v1/play/' in JS and '/api/v1/games/' in JS
    assert '/releases/' in JS and '/artifacts/' in JS and 'game.join_code' in JS
    assert 'POST' not in JS and 'expires_at' not in JS and 'setTimeout' not in JS
    assert 'navigator.clipboard.writeText(join_code)' in JS
    assert JS.count("clipboard") == 1 and "clipboard" not in HTML
    assert 'readonly id="code"' in HTML and "Copy join code" in HTML
    assert "Paste and join" in HTML and "BLAKE3" in HTML
    assert HTML.index("Direct peers learn network addresses") < HTML.index('id="download"')
    assert "A team invite grants project rights" in HTML
    assert "Projects &gt; Team &gt; Join" in HTML and 'mirai kai join "$invite"' in HTML
    assert "mirai-engine/mirai/releases" in HTML and "docs/game" in HTML
    assert 'href="/games/"' in HTML
    assert "no-referrer" in HTML
    assert not re.search(r"localStorage|sessionStorage|cookie|indexedDB|innerHTML|console\.", JS)
    assert not re.search(r"location\.(search|hash|href)|URLSearchParams", JS)
    assert "link.download = filename(game)" in JS
    name = JS.split("function filename(game) {")[1].split("\n}")[0]
    assert "game.game_id" in name and "game.release_id" in name
    assert not re.search("invite|token|code|playPath|location", name, re.I)
    for target in ("linux_x86_64", "windows_x86_64", "darwin_arm64"):
        assert target in HTML
    for hint in ("has_ipv4", "has_ipv6", "has_mapped"):
        assert hint in JS


def test_caddy_skips_invite_logs_and_proxies_only_the_api():
    assert "method GET" in CADDY and "handle @read" in CADDY and "reverse_proxy 127.0.0.1:8080" in CADDY
    assert "@invites path /play/* /api/v1/play/* /join/*" in CADDY
    assert "log_skip @invites" in CADDY
    assert "request>headers>Referer delete" in CADDY
    assert "/games/* /play/* /join/*" in CADDY and "rewrite * /index.html" in CADDY
    assert "auto_https off" not in CADDY


@pytest.mark.skipif(not shutil.which("node"), reason="JavaScript runtime unavailable")
@pytest.mark.parametrize("route", ["home", "lookup", "team", "invalid", "games", "play"])
def test_landing_routes(route):
    script = r"""
const assert = require("node:assert/strict");
const vm = require("node:vm");
const nodes = {};
const downloads = [], requests = [], copies = [];
const lookup = id => nodes[id] ??= {
  value: "", hidden: true, select() { this.selected = true; }
};
const route = process.argv[1];
const token = "c".repeat(64);
const game_id = "a".repeat(32);
const release_id = "b".repeat(32);
const invite = "kai8" + "x".repeat(200);
const endpoint = {
  home: "/", lookup: "/games/", team: "/join/" + invite, invalid: "/join/" + token,
  play: "/play/" + token, games: "/games/" + game_id
}[route];
const game = {
  game_id, release_id, join_code:"secret", publisher: "Studio", active: true, guests_allowed: true,
  joining_open: true, current_players: 1, max_players: 2, route_hints: {has_ipv6:true},
  artifacts: [{target:"linux_x86_64", size:1234, digest:"d".repeat(64), entry:"Pilot"}]
};
let ended = false, deny = true;
const context = {
  location: {pathname:endpoint, search:"?plan=pro", hash:"#checkout=success"},
  crypto: require("node:crypto").webcrypto, TextEncoder,
  setTimeout: () => 1, clearTimeout: () => {},
  navigator: {platform:"Linux x86_64", clipboard:{async writeText(code) {
    copies.push(code);
    if (deny) throw Error("denied");
  }}},
  document: {getElementById:lookup, createElement: () => ({
    click() { downloads.push([this.href, this.download]); }
  })},
  async fetch(path, options) {
    requests.push(path);
    assert.equal(options.cache, "no-store");
    assert.equal(options.credentials, "omit");
    assert.equal(options.redirect, "error");
    assert.equal(options.method ?? "GET", "GET");
    assert.equal(options.body, undefined);
    assert.equal(path, "/api/v1" + endpoint);
    return {ok:!ended,status:404,json:async () => structuredClone(game)};
  }
};
vm.runInNewContext(require("node:fs").readFileSync("play.js","utf8"),context);
(async () => {
  await new Promise(setImmediate);
  assert.equal(downloads.length,0);
  assert.deepEqual(copies,[]);
  assert.equal(nodes.home.hidden,route !== "home");
  assert.equal(nodes.online.hidden,route !== "home");
  if (route === "home" || route === "lookup") {
    assert.equal(nodes.lookup.hidden,false);
    context.location.assign = url => assert.equal(url,"/games/" + game_id);
    lookup("gameId").value = game_id.toUpperCase();
    nodes.lookup.onsubmit({preventDefault() {}});
    assert.deepEqual(requests,[]);
    return;
  }
  if (route === "team" || route === "invalid") {
    assert.deepEqual(requests,[]);
    assert.equal(lookup("team").hidden,route === "invalid");
    assert.equal(lookup("invite").value,route === "team" ? invite : "");
    assert.equal(lookup("download").hidden,true);
    return;
  }
  assert.equal(requests.length,1);
  assert.match(nodes.size.textContent,/bytes/);
  assert.equal(nodes.digest.textContent,game.artifacts[0].digest);
  assert.match(nodes.command.textContent,/^b3sum mirai-/);
  if (route === "play") {
    assert.equal(nodes.host.textContent,"Guests allowed");
    assert.match(nodes.policy.textContent,/without an account/);
    assert.equal(nodes.download.textContent,"Download and copy code");
  } else {
    assert.equal(nodes.kind.textContent,"Latest public release");
    assert.equal(lookup("match").hidden,true);
  }
  assert.equal(nodes.download.hidden,false);
  nodes.target.value = "windows_x86_64";
  nodes.target.onchange();
  assert.equal(nodes.download.hidden,true);
  nodes.target.value = "linux_x86_64";
  nodes.target.onchange();
  await nodes.download.onclick();
  assert.deepEqual(downloads, [[
    "/api/v1/games/"+game_id+"/releases/"+release_id+"/artifacts/linux_x86_64",
    "mirai-"+game_id+"-"+release_id+"-linux_x86_64.mrel"
  ]]);
  if (route === "games") {
    assert.deepEqual(copies,[]);
    assert.equal(requests.length,2);
    return;
  }
  await new Promise(setImmediate);
  assert.deepEqual(copies,["secret"]);
  assert.equal(nodes.admission.hidden,false);
  assert.equal(nodes.code.selected,true);
  assert.equal(nodes.code.value,"secret");
  deny = false;
  await nodes.copy.onclick();
  await nodes.renew.onclick();
  assert.equal(copies.length,3);
  game.current_players = 2;
  await nodes.download.onclick();
  assert.equal(nodes.download.hidden,true);
  assert.match(nodes.status.textContent,/full/);
  game.current_players = 1;
  game.guests_allowed = false;
  await nodes.retry.onclick();
  assert.equal(nodes.host.textContent,"Account-only match");
  assert.match(nodes.status.textContent,/disabled anonymous guests/);
  assert.equal(nodes.publicGame.href,"/games/" + game_id);
  for (const name of ["download","renew","admission","install"]) {
    assert.equal(nodes[name].hidden,true);
  }
  assert.equal(nodes.retry.hidden,false);
  assert.equal(copies.length,3);
  ended = true;
  await nodes.retry.onclick();
  assert.match(nodes.status.textContent,/revoked/);
  assert.equal(nodes.code.value,"");
  assert.equal(downloads.length,1);
  assert.equal(requests.filter(s => s.endsWith("/join")).length,0);
})().catch(e => { console.error(e); process.exitCode=1; });
"""
    subprocess.run(["node", "-e", script, route], check=True, cwd=WEB, timeout=10)


@pytest.mark.skipif(not shutil.which("node"), reason="JavaScript runtime unavailable")
def test_self_service_checkout():
    assert 'src="/billing.js"' in HTML and 'id="upgrade"' in HTML
    assert "Copy Kai Pro code" in HTML and "Continue to Polar" in HTML
    assert "log_skip @billing" in CADDY and "/billing.js" in CADDY
    for action in ("login", "checkout", "webhooks/polar"):
        assert f"/api/v1/billing/{action}" in CADDY
    js = (WEB / "billing.js").read_text()
    assert not re.search(r"localStorage|sessionStorage|cookie|indexedDB|innerHTML|console\.", js)
    script = r"""
const assert = require("node:assert/strict");
const vm = require("node:vm");
const js = require("fs").readFileSync("billing.js", "utf8");
async function exercise(scenario) {
  const elements = {};
  const element = id => elements[id] ??= {
    validity: {valid: true}, focus(){}, setAttribute(){},
    add(x){this.items.push(x)}, remove(){this.items.shift()},
    replaceChildren(){this.items = []; this.value = ""}
  };
  const calls = [], links = [];
  const ticket = "f".repeat(64), id = "a".repeat(32);
  const url = scenario === "bad" ? "https://polar.sh.example.com/pay"
    : scenario === "sandbox" ? "https://sandbox.polar.sh/pay" : "https://polar.sh/pay";
  const orgs = [{name:"Already covered", pro:true, id:"b".repeat(32)}];
  if (scenario !== "covered") orgs.push({name:"<name>", pro:false, id});
  vm.runInNewContext(js, {
    document:{getElementById:element}, window:{addEventListener(){}},
    location:{pathname:"/", assign:link=>links.push(link)},
    URL, AbortController, Option:class {constructor(text,value){Object.assign(this,{text,value})}},
    async fetch(path, init){
      assert.equal(init.method,"POST");
      assert.equal(init.headers["X-Kai-Billing"],"1");
      assert.equal(init.credentials,"omit");
      assert.equal(init.redirect,"error");
      calls.push([path,init.body]);
      return {ok:scenario!=="expired",status:403,
              json:async()=>({ticket,orgs,url,sandbox:scenario==="sandbox"})};
    }
  });
  const event = {preventDefault(){}};
  const wait = () => new Promise(resolve=>setImmediate(resolve));
  const code = element("billing-code"), org = element("organization");
  element("upgrade").onclick();
  code.value = "c".repeat(240);
  element("connect").onsubmit(event);
  await wait();
  assert.equal(code.value,"");
  assert.deepEqual(calls,[["/api/v1/billing/login","c".repeat(240)]]);
  assert.equal(element("checkout").disabled,true);
  if (scenario === "expired" || scenario === "covered") {
    assert.match(element("billing-status").textContent,/expired|already have/);
    element("choose").onsubmit(event);
    assert.equal(calls.length,1);
    return;
  }
  assert.equal(org.items[1].disabled,true);
  org.selectedOptions=[org.items[2]];
  org.value=id;
  org.onchange();
  element("choose").onsubmit(event);
  element("choose").onsubmit(event);
  await wait();
  assert.equal(calls.length,2);
  assert.deepEqual(calls[1],["/api/v1/billing/checkout",ticket+id]);
  assert.deepEqual(links,scenario==="bad"?[]:[url]);
}
Promise.all(["live","bad","expired","covered","sandbox"].map(exercise))
  .catch(error=>{console.error(error);process.exitCode=1});
"""
    subprocess.run(["node", "-e", script], check=True, cwd=WEB, timeout=10)

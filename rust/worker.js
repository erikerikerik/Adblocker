const api = globalThis.browser || chrome;
const dnr = api.declarativeNetRequest;
const events = [];
const endpoint = "http://127.0.0.1:38471/sync";
let pending = Promise.resolve();

async function sync(toggle = false) {
  const state = await api.storage.local.get(["revision", "paused", "local","expires"]);
  let policy;
  const batch = events.splice(0,100);
  try {
    const response = await fetch(endpoint, {
      method:"POST", redirect:"error", credentials:"omit",
      headers:{"X-StreamGuard":token},
      body:JSON.stringify({client, timers:true, revision:state.revision, paused:!!(state.paused || state.local), events:batch}),
      signal:AbortSignal.timeout(5000)
    });
    if (!response.ok) throw Error("Desktop unavailable");
    policy = await response.json();
  } catch {
    events.unshift(...batch);
    events.splice(200);
  }
  const local = toggle ? !state.local : !!state.local;
  const desktop = policy?.paused ?? state.paused ?? false;
  const paused = local || desktop;
  const revision = policy?.revision ?? state.revision;
  const expires = policy?.expires ?? state.expires ?? {};
  const now = Date.now()/1000;
  const overdue = Object.values(expires).some(end=>end>0 && end<=now);
  if (overdue || desktop !== !!state.paused || local !== !!state.local || policy?.rules || !state.revision ||
      (await dnr.getEnabledRulesets()).includes("ads")) {
    const active = await dnr.getDynamicRules();
    const options = {removeRuleIds:active.map(r=>r.id),addRules:[]};
    if (!paused) {
      options.addRules = policy?.rules ?? (await api.storage.local.get("saved")).saved ?? await (await fetch(api.runtime.getURL("rules.json"))).json();
      options.addRules = options.addRules.filter(rule=>!(rule.id in expires) || expires[rule.id]>now);
    }
    await dnr.updateDynamicRules(options);
    await dnr.updateEnabledRulesets({disableRulesetIds:["ads"]});
    for(const id of Object.keys(expires)) if(expires[id]<=now) expires[id]=0;
    const next = {local,paused:desktop,revision:revision || "bundle",expires};
    if (policy?.rules) next.saved = policy.rules;
    await api.storage.local.set(next);
    if (policy) {
      await fetch(endpoint, {
        method:"POST",redirect:"error",credentials:"omit",headers:{"X-StreamGuard":token},
        body:JSON.stringify({client,timers:true,revision,paused}),signal:AbortSignal.timeout(3000)
      }).catch(()=>{});
    }
  }
  return {local,desktop,connected:!!policy};
}
function run(toggle) {
  pending = pending.catch(()=>{}).then(()=>sync(toggle));
  return pending;
}
api.runtime.onMessage.addListener((m,sender,respond)=>{
  run(m.toggle).then(respond,e=>respond({error:e.message}));
  return true;
});
api.alarms.onAlarm.addListener(()=>run(false));
api.alarms.get("sync").then(existing=>{
  if (!existing) api.alarms.create("sync",{periodInMinutes:1});
});
api.runtime.onInstalled.addListener(async ()=>{
  await api.storage.local.remove(["revision","saved","expires"]);
  await run(false);
});
try {
  dnr.onRuleMatchedDebug?.addListener(({request,rule})=>{
    if (!request.incognito && events.length<200) {
      events.push({host:new URL(request.url).hostname,id:rule.ruleId});
    }
  });
} catch { /* Feedback is optional for temporary extensions. */ }
run(false);

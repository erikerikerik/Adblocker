const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const store = {};
let clock=1000;
let rules = [], paused = false, revision = "1", online = true, enabled = true;
const event = {addListener(){}};
const browser = {
  declarativeNetRequest:{
    getEnabledRulesets:async()=>enabled?["ads"]:[],
    getDynamicRules:async()=>rules,
    updateEnabledRulesets:async()=>{enabled=false},
    updateDynamicRules:async options=>{rules=options.addRules}
  },
  alarms:{get:async()=>true,onAlarm:event},
  storage:{local:{get:async()=>({...store}),set:async v=>Object.assign(store,v)}},
  runtime:{onMessage:event,onInstalled:event}
};
const fetch = async (url,options)=>{
  if (!online) throw Error("offline");
  const body = JSON.parse(options.body);
  return {ok:true,json:async()=>({revision,paused,expires:revision==="3"?{1:2}:{},rules:body.revision===revision?undefined:revision==="2"?[]:[{id:1}]})};
};
const run = vm.runInNewContext(fs.readFileSync(__dirname+"/worker.js","utf8")+"\nrun",
  {browser,fetch,client:"Firefox",token:"test",AbortSignal,Date:{now:()=>clock}});
(async()=>{
  await run(false);
  assert.equal(rules.length,1);
  assert.equal(enabled,false);
  paused=true; await run(false); assert.equal(rules.length,0);
  paused=false; await run(false); assert.equal(rules.length,1);
  online=false; await run(true); assert.equal(rules.length,0);
  await run(true); assert.equal(rules.length,1);
  online=true;revision="2";await run(false);assert.equal(rules.length,0);
  revision="3";await run(false);assert.equal(rules.length,1);
  online=false;clock=2000;await run(false);assert.equal(rules.length,0);
  await run(true);await run(true);assert.equal(rules.length,0);
  console.log("Pause, resume, deletion and offline expiry passed");
})();

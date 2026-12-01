const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const sandbox={window:{}};vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../guild-simulator.js'),'utf8'),sandbox);const s=sandbox.window.CheonhoSimulator;
const party=['S','S','S','B','B'].map(rank=>({rank,...s.hunters[rank]}));
assert(s.validateAdmission('S',party));assert(!s.validateAdmission('S',party.slice(1)));assert(s.validateAdmission('A',party));
const r=s.simulate({grade:'S',party,boss:s.bosses.S,healer:0});assert(r.turn<=32);assert(r.members.every(m=>m.hp>=0&&m.mp>=0));assert(r.logs.every(l=>l.events.filter(e=>e.includes('참여자')&&!e.startsWith('보스')).length<=5));
assert.equal(s.simulate({grade:'A',party:[{rank:'S',...s.hunters.S}],boss:{...s.bosses.A,hp:1},healer:0}).outcome,'victory');
assert.equal(s.simulate({grade:'A',party:[{rank:'F',...s.hunters.F}],boss:s.bosses.A,healer:0}).outcome,'defeat');
assert.equal(s.simulate({grade:'S',party,boss:{...s.bosses.S,limit:1},healer:0}).outcome,'limit');
assert.throws(()=>s.simulate({grade:'S',party,boss:{...s.bosses.S,limit:Infinity},healer:0}));console.log('Simulator tests passed');

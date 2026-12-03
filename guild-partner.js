(()=>{'use strict';
const departments={azure:'청룡 · 던전공략부',white:'백호 · 구조의료부',black:'현무 · 지원보급부'};
const fallback='data:image/svg+xml,'+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="400" height="400"><rect width="400" height="400" fill="#292b35"/><circle cx="200" cy="145" r="62" fill="#777b8b"/><path d="M70 370v-50a130 130 0 0 1 260 0v50" fill="#777b8b"/></svg>');


const partnerCrests={"azure":"M5 23c0-7 7-5 7-10l-3-4 6 2 4-6 1 6 6 2-5 4c5 5 1 11-5 10M8 27l5-4m6-4 5 1M13 15l4-1","white":"m6 11 1-6 6 4h6l6-4 1 6-1 12-9 6-9-6ZM7 13l6 3m12-3-6 3M8 20l5 1m11-1-5 1m-5 3 2 2 2-2M16 10v5","black":"m9 8 7-3 7 3 4 10-4 8H9l-4-8ZM9 8l3 6h8l3-6m-11 6-3 12m11-12 3 12m-11-6h8M16 5V2M5 15l-3-2m25 2 3-2M8 26l-3 3m19-3 3 3","gate":"M7 28V13a9 9 0 0 1 18 0v15M3 28h26M12 28V15a4 4 0 0 1 8 0v13"};
function partnerCrest(key){return '<svg viewBox="0 0 64 64" aria-hidden="true"><path class="crest-rays" d="M32 1v6m0 50v6M1 32h6m50 0h6M10 10l4 4m36 36 4 4M10 54l4-4m36-36 4-4"/><circle cx="32" cy="32" r="26"/><circle class="crest-inner" cx="32" cy="32" r="22"/><path transform="translate(14 14) scale(1.125)" d="'+(partnerCrests[key]||partnerCrests.gate)+'"/></svg>';}
function paintPartnerCrest(c,key,x,y,r){
 c.save();c.translate(x,y);c.fillStyle='#191923';c.beginPath();c.arc(0,0,r,0,Math.PI*2);c.fill();
 c.strokeStyle='#cdd0df';c.lineWidth=1.5;c.beginPath();c.arc(0,0,r,0,Math.PI*2);c.stroke();
 c.strokeStyle='#b4556b';c.lineWidth=1;c.beginPath();c.arc(0,0,r-6,0,Math.PI*2);c.stroke();
 for(let i=0;i<12;i++){c.save();c.rotate(i*Math.PI/6);c.beginPath();c.moveTo(0,-r-3);c.lineTo(0,-r-8);c.stroke();c.restore();}
 c.save();c.scale(r/23,r/23);c.translate(-16,-16);c.strokeStyle='#e5e6ef';c.lineWidth=1.5;c.lineJoin='round';c.lineCap='round';c.stroke(new Path2D(partnerCrests[key]||partnerCrests.gate));c.restore();c.restore();
}

function drawPartnerCard(canvas,members,images,round){
 canvas.width=1600;canvas.height=1080;const c=canvas.getContext('2d');
 const W=1600,H=1080;const bg=c.createLinearGradient(0,0,W,H);bg.addColorStop(0,'#22232e');bg.addColorStop(.48,'#101118');bg.addColorStop(1,'#24131c');c.fillStyle=bg;c.fillRect(0,0,W,H);
 const glow=c.createRadialGradient(800,480,10,800,480,750);glow.addColorStop(0,'#7e233127');glow.addColorStop(1,'#7e233100');c.fillStyle=glow;c.fillRect(0,0,W,H);
 c.save();c.strokeStyle='#8d54651a';c.lineWidth=1;
 for(const cx of [125,1475]){for(const r of [180,240,310]){c.beginPath();c.arc(cx,530,r,0,Math.PI*2);c.stroke();}for(let a=0;a<12;a++){c.save();c.translate(cx,530);c.rotate(a*Math.PI/6);c.beginPath();c.moveTo(290,0);c.lineTo(330,0);c.stroke();c.restore();}}
 c.restore();
 c.strokeStyle='#ffffff04';c.lineWidth=1;for(let y=0;y<H;y+=6){c.beginPath();c.moveTo(0,y);c.lineTo(W,y);c.stroke();}
 function line(x,y,x2,y2,color,width=1){c.strokeStyle=color;c.lineWidth=width;c.beginPath();c.moveTo(x,y);c.lineTo(x2,y2);c.stroke();}
 function frame(x,y,w,h,cut){c.beginPath();c.moveTo(x+cut,y);c.lineTo(x+w,y);c.lineTo(x+w,y+h-cut);c.lineTo(x+w-cut,y+h);c.lineTo(x,y+h);c.lineTo(x,y+cut);c.closePath();}
 function text(value,x,y,font,color,max=Infinity){c.font=font;c.fillStyle=color;const chars=Array.from(String(value));let label=chars.join('');while(c.measureText(label).width>max&&chars.length){chars.pop();label=chars.join('')+'…';}c.fillText(label,x,y);}
 c.textAlign='left';text('天護  /  CHEONHO',76,85,'600 22px sans-serif','#d7d9e4');c.textAlign='right';text('PARTNER RECORD  /  '+String(round).padStart(3,'0'),1524,85,'18px monospace','#8f929f');
 // Fine engraved border, clipped corners and crimson corner pins.
 c.save();c.strokeStyle='#8e909f66';c.lineWidth=1;frame(36,34,1528,1012,26);c.stroke();c.strokeStyle='#585a6833';frame(48,46,1504,988,22);c.stroke();c.restore();
 for(const x of [76,1524]){line(x,130,x,185,'#c55c73',3);line(x,910,x,965,'#c55c73',3);}
 line(76,112,1524,112,'#ffffff20');line(76,112,240,112,'#d9576b',3);
 c.textAlign='center';text('함께할 당신의 파트너',800,183,'600 38px sans-serif','#f5f5fa');text('BOUND BY THE SAME MISSION',800,218,'16px monospace','#9a9daa');
 for(const side of [-1,1]){c.save();c.translate(800+side*380,182);c.scale(side,1);c.strokeStyle='#b4b8c666';c.lineWidth=1;
 for(let j=0;j<4;j++){c.beginPath();c.moveTo(j*28,8);c.quadraticCurveTo(j*28+12,-15,j*28+28,-18);c.quadraticCurveTo(j*28+23,4,j*28,8);c.stroke();}c.beginPath();c.moveTo(-8,18);c.lineTo(130,-19);c.stroke();c.restore();}
 const metal=c.createLinearGradient(660,0,940,0);metal.addColorStop(0,'#858a9a');metal.addColorStop(.45,'#f1f3fa');metal.addColorStop(1,'#767b8c');
 line(649,498,951,498,'#a9445644',1);
 for(let i=0;i<5;i++){c.save();c.translate(696+i*52,498);c.rotate(-.5);c.strokeStyle='#05060c';c.lineWidth=17;c.beginPath();c.roundRect(-38,-18,76,36,18);c.stroke();c.strokeStyle=metal;c.lineWidth=8;c.stroke();c.strokeStyle='#ffffff48';c.lineWidth=1;c.stroke();c.restore();}
 c.textAlign='center';paintPartnerCrest(c,'gate',800,498,55);text('LINKED',800,595,'16px monospace','#e39bae');
 members.forEach((m,i)=>{const x=i?960:140,y=280,w=500,h=500,im=images[i],s=Math.min(im.width,im.height);
 c.save();frame(x,y,w,h,22);c.clip();c.drawImage(im,(im.width-s)/2,(im.height-s)/2,s,s,x,y,w,h);
 const shade=c.createLinearGradient(0,y+h-120,0,y+h);shade.addColorStop(0,'#0b0d1300');shade.addColorStop(1,'#090a12a0');c.fillStyle=shade;c.fillRect(x,y,w,h);c.restore();
 const edge=c.createLinearGradient(x,y,x+w,y+h);edge.addColorStop(0,'#e3e6ef');edge.addColorStop(.3,'#727788');edge.addColorStop(1,'#c9cbd6');c.strokeStyle=edge;c.lineWidth=2;frame(x-1,y-1,w+2,h+2,22);c.stroke();
 // Double photographic mount with extended corner brackets.
 c.save();c.strokeStyle='#c2c5d344';c.lineWidth=1;frame(x-10,y-10,w+20,h+20,27);c.stroke();c.restore();
 line(x-14,y+64,x-14,y-14,'#bec2d3',3);line(x-14,y-14,x+64,y-14,'#bec2d3',3);
 line(x+w+14,y+h-64,x+w+14,y+h+14,'#bec2d3',3);line(x+w+14,y+h+14,x+w-64,y+h+14,'#bec2d3',3);
 line(x+30,y+14,x+98,y+14,'#ed6c80',3);line(x+w-14,y+h-30,x+w-14,y+h-98,'#ed6c80',3);
 paintPartnerCrest(c,m.department,x+w-45,y+h-42,29);
 c.textAlign='left';text(i?'PARTNER':'YOU',x+22,y+h-24,'600 16px monospace','#f7f7fb');
 c.textAlign='center';text(m.name,x+w/2,845,'600 36px sans-serif','#fff',480);
 c.font='600 20px sans-serif';const rank=m.rank?m.rank+'등급':'미인증',rw=c.measureText(rank).width+32;c.fillStyle='#a22e4338';c.beginPath();c.roundRect(x+w/2-rw/2,869,rw,34,5);c.fill();text(rank,x+w/2,893,'600 20px sans-serif','#f6a1b1');
 text(departments[m.department]||'부서 미등록',x+w/2,943,'23px sans-serif','#bfc2d0',480);
 });
 line(76,996,1524,996,'#ffffff20');
 c.save();c.translate(800,996);c.rotate(Math.PI/4);c.fillStyle='#1b151e';c.fillRect(-14,-14,28,28);c.strokeStyle='#ba6980';c.lineWidth=1;c.strokeRect(-7,-7,14,14);c.restore();c.textAlign='left';text('CHEONHO HUNTER GUILD',76,1038,'17px monospace','#777b8b');c.textAlign='right';text('TWO HUNTERS. ONE CONNECTION.',1524,1038,'17px monospace','#a2a5b1');
}

function create(api){const d=document,button=d.createElement('button');button.type='button';button.className='partner-float';button.hidden=true;button.setAttribute('aria-label','파트너 매칭');button.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 15 6-6M8 16l-1 1a4 4 0 0 1-6-6l5-5a4 4 0 0 1 6 0m0 12a4 4 0 0 0 6 0l5-5a4 4 0 0 0-6-6l-1 1"/></svg><span>파트너 매칭</span>';d.body.append(button);
const dialog=d.createElement('dialog');dialog.className='partner-dialog';dialog.setAttribute('aria-labelledby','partnerHeading');dialog.innerHTML='<div class="partner-head"><h2 id="partnerHeading">파트너 매칭</h2><button type="button" aria-label="닫기">×</button></div><p class="partner-note">이번 회차의 파트너를 만나보세요. 매칭된 두 사람은 관리자 초기화 전까지 같은 결과를 확인합니다.</p><div class="partner-result" hidden></div><p class="partner-status" role="status"></p><div class="partner-actions"><button type="button" data-action="match">매칭하기</button><button type="button" data-action="save" hidden>결과 이미지 저장</button><button type="button" data-action="reset" hidden>전체 매칭 초기화</button></div>';d.body.append(dialog);
const $=s=>dialog.querySelector(s),status=$('.partner-status'),result=$('.partner-result'),match=$('[data-action=match]'),save=$('[data-action=save]'),resetButton=$('[data-action=reset]');let state=null,busy=false,generation=0,userId=null;
const allowed=()=>!!api.getUser()&&api.getApproved();
function sync(){const uid=api.getUser()?.id||null;if(uid!==userId||!allowed()){generation++;state=null;result.replaceChildren();result.hidden=true;dialog.close();userId=uid;}button.hidden=!allowed();resetButton.hidden=!api.getAdmin();}
function message(e){return /schema cache|does not exist/i.test(e?.message||'')?'파트너 매칭 DB 설정이 아직 적용되지 않았습니다.':e?.message||'처리하지 못했습니다. 다시 시도해 주세요.';}
async function portrait(p){if(!p)return fallback;const r=api.client.storage.from('character-portraits').getPublicUrl(p);const url=r.data.publicUrl;if(new URL(url).protocol!=='https:')throw Error('프로필 이미지 주소를 확인해 주세요.');return url;}
async function paint(data,g){const members=await Promise.all(data.members.map(async m=>({...m,url:await portrait(m.portrait_path)})));if(g!==generation||!allowed())return;state={...data,members};result.replaceChildren();for(let i=0;i<members.length;i++){if(i){const chain=d.createElement('div');chain.className='partner-chain';chain.setAttribute('aria-hidden','true');chain.innerHTML='<div class="partner-link-line"></div><div class="partner-link-seal">'+partnerCrest('gate')+'</div><small>LINKED</small>';result.append(chain);}const m=members[i],card=d.createElement('div');card.className='partner-person';const img=d.createElement('img');img.src=m.url;img.alt=m.name+' 프로필';img.onerror=()=>{img.onerror=null;img.src=fallback};const name=d.createElement('strong');name.textContent=m.name;const rank=d.createElement('span');rank.textContent=m.rank?m.rank+'등급':'미인증';const dept=d.createElement('span');dept.textContent=departments[m.department]||'부서 미등록';const portraitFrame=d.createElement('div');portraitFrame.className='partner-portrait';portraitFrame.append(img);rank.className='partner-rank';const label=d.createElement('small');label.className='partner-role';label.textContent=i?'PARTNER':'YOU';portraitFrame.append(label);const crest=d.createElement('div');crest.className='partner-team-crest';crest.innerHTML=partnerCrest(m.department);portraitFrame.append(crest);card.dataset.team=m.department||'guild';card.append(portraitFrame,name,rank,dept);result.append(card);}result.hidden=!members.length;save.hidden=!members.length;match.hidden=!!members.length;status.textContent=members.length?'서로의 파트너로 연결되었습니다.':'버튼을 누르면 무작위 상대와 즉시 연결됩니다.';}
async function run(rpc){if(busy||!allowed())return;busy=true;const g=++generation;dialog.querySelectorAll('.partner-actions button').forEach(b=>b.disabled=true);status.textContent='확인 중…';try{const {data,error}=await api.client.rpc(rpc);if(error)throw error;if(g!==generation||!allowed())return;await paint(data,g);}catch(e){if(g===generation)status.textContent=message(e);}finally{busy=false;dialog.querySelectorAll('.partner-actions button').forEach(b=>b.disabled=false);}}
button.onclick=()=>{sync();if(allowed()){dialog.showModal();run('get_my_partner_v1');}};$('.partner-head button').onclick=()=>dialog.close();dialog.onclick=e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)dialog.close();}};match.onclick=()=>run('match_my_partner_v1');resetButton.onclick=()=>{if(api.getAdmin()&&confirm('전체 이용자의 파트너 매칭을 초기화할까요? 초기화 후 다시 매칭할 수 있습니다.'))run('admin_reset_partners_v1');};
save.onclick=async()=>{if(!state||busy)return;busy=true;save.disabled=true;const g=generation;try{await d.fonts.ready;const images=await Promise.all(state.members.map(m=>new Promise((resolve,reject)=>{const im=new Image();im.crossOrigin='anonymous';im.onload=()=>resolve(im);im.onerror=()=>reject(Error('이미지를 저장하지 못했습니다. 창을 다시 열어주세요.'));im.src=m.url;})));if(g!==generation||!allowed())return;const canvas=d.createElement('canvas');drawPartnerCard(canvas,state.members,images,state.round);const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/png'));if(!blob)throw Error('이미지를 저장하지 못했습니다.');if(g!==generation||!allowed())return;const url=URL.createObjectURL(blob),a=d.createElement('a');a.href=url;a.download='천호-파트너-'+state.round+'.png';a.click();setTimeout(()=>URL.revokeObjectURL(url),60000);status.textContent='결과 이미지를 저장했습니다.';}catch(e){if(g===generation)status.textContent=message(e);}finally{busy=false;save.disabled=false;}};
setInterval(()=>{sync();if(dialog.open&&!busy)run('get_my_partner_v1');},10000);return{sync,reset(){generation++;state=null;dialog.close();button.hidden=true;result.replaceChildren();}};}
window.CheonhoPartner={create,drawPartnerCard};})();

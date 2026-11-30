(function(){
'use strict';
const ranks='FEDCBAS';
function rankOf(rank,fallback=''){return ranks.includes(rank)&&rank?.length===1?rank:ranks[Math.max(0,Math.min(6,(fallback.match(/★/g)||[]).length-1))]}
function renderDifficulty(rank,fallback){const r=rankOf(rank,fallback);return `<span class="quest-grade" aria-label="${r}등급">${r}등급 <span aria-hidden="true">${'★'.repeat(ranks.indexOf(r)+1)}</span></span>`}
function toQuest(q){return {...q,difficulty:rankOf(q.rank),reward:Number(q.reward_amount)===0?'보상 없음':`${q.reward_mode==='team_pool'?'전체':'1인당'} ${Number(q.reward_amount).toLocaleString()}G`,test:Boolean(q.test),max:Number(q.max)}}
function create(api){const form=document.getElementById('questCreateForm');if(!form)return {};const status=document.getElementById('questCreateStatus'),random=document.getElementById('questRandom'),submit=form.querySelector('[type=submit]'),boss=form.querySelector('fieldset');let busy=false,requestId=null;
const bossDesign=window.CheonhoBossCatalog?.mount(form);
const fields=['category','rank','max_members','reward_mode','title','description','client','duration','reward_amount','boss_name','boss_hp','boss_damage','player_damage','boss_kind'];
const el=k=>form.elements.namedItem(k);
function sync(){const raid=el('category').value==='raid';boss.hidden=!raid;boss.disabled=!raid;boss.querySelectorAll('input,select').forEach(x=>x.required=raid)}
function lock(value){busy=value;random.disabled=value;submit.disabled=value;for(const k of fields)el(k).disabled=value;sync();if(value)boss.disabled=true}
function payload(){const p=Object.fromEntries(fields.map(k=>[k,el(k).value.trim()]));for(const k of ['max_members','reward_amount','boss_hp','boss_damage','player_damage'])if(p[k]!=='')p[k]=Number(p[k]);return p}
form.addEventListener('input',()=>{if(!busy)requestId=null});el('category').addEventListener('change',sync);
random.addEventListener('click',async()=>{if(busy||!api.getAdmin())return;const p=payload();if(!el('max_members').reportValidity())return;lock(true);status.textContent='선택한 조건으로 내용을 만드는 중…';try{const {data,error}=await api.client.rpc('admin_random_quest_draft_v1',{p_category:p.category,p_rank:p.rank,p_max_members:p.max_members,p_reward_mode:p.reward_mode});if(error)throw error;for(const k of fields)if(data[k]!=null)el(k).value=data[k];requestId=null;bossDesign?.sync();status.textContent='내용을 확인하거나 수정한 뒤 퀘스트 등록을 눌러 주세요.'}catch(e){status.textContent='랜덤 생성 실패: '+e.message}finally{lock(false)}});
form.addEventListener('submit',async e=>{e.preventDefault();if(busy||!api.getAdmin()||!form.reportValidity())return;const p=payload();requestId??=crypto.randomUUID();lock(true);status.textContent='퀘스트를 등록하는 중…';try{const {error}=await api.client.rpc('admin_create_quest_v1',{p_request_id:requestId,p_payload:p});if(error)throw error;requestId=null;form.reset();bossDesign?.sync();status.textContent='등록 완료. 이용자 퀘스트 목록에 반영했습니다.';try{await api.onCreated()}catch(refreshError){status.textContent='퀘스트는 등록됐습니다. 목록 갱신에 실패했으니 새로고침해 주세요.'}}catch(e){status.textContent='등록 실패: '+e.message}finally{lock(false)}});sync();return {};
}
window.CheonhoQuestBuilder={create,toQuest,renderDifficulty};
})();

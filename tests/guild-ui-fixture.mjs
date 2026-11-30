import {readFileSync} from 'node:fs';
// Supply the new endpoints for legacy tests; their original RPC mocks stay intact.
export function installGuildFixture(w,client,html){
 const list=Function('return '+html.match(/(?:const|let) quests=(\[[\s\S]*?\]);/)[1])();const original=client.rpc.bind(client);
 client.rpc=async(name,args)=>{
  if(name==='get_my_access_v1'){const wallet=await original('get_my_wallet');return {data:{approved:true,is_admin:Boolean((Array.isArray(wallet.data)?wallet.data[0]:wallet.data)?.is_admin),hp:200,mp:200,recovery_until:null,server_time:new Date().toISOString()},error:null}}
  if(['admin_get_member_approvals_v1','admin_get_private_inventory_v1'].includes(name))return {data:[],error:null};
  if(name==='get_my_profile_summary_v1')return {data:{spent_gold:0,slots_used:0,slots_total:25,resale_items:[]},error:null};
  if(['get_my_completed_quests_v1','admin_get_completed_quests_v1','admin_get_raid_rosters_v1','admin_get_member_cards_v1'].includes(name))return {data:[],error:null};
  if(name==='get_visible_quests_v1')return {data:list.map(q=>({quest_id:q.id})),error:null};
  if(name==='get_my_character_v1')return {data:{department:null,rank:null,title_id:null,portrait_path:null,version:0,titles:[]},error:null};
  if(name==='admin_get_grant_items_v1')return original('get_shop_items');
  if(name==='admin_get_used_items_for_member_v1'){const r=await original('admin_get_used_items');return {...r,data:(r.data||[]).filter(x=>x.user_id===args.p_user_id)}}
  return original(name,args);
 };
 if(w.HTMLDialogElement){w.HTMLDialogElement.prototype.close=function(){this.removeAttribute('open')};w.HTMLDialogElement.prototype.showModal=function(){this.setAttribute('open','')}}
 w.eval(readFileSync(new URL('../guild-membership.js',import.meta.url),'utf8'));
 w.eval(readFileSync(new URL('../guild-character.js',import.meta.url),'utf8'));
 w.eval(readFileSync(new URL('../guild-operations.js',import.meta.url),'utf8'));
 w.eval(readFileSync(new URL('../guild-item-use.js',import.meta.url),'utf8'));
}

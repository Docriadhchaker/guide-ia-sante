import test from 'node:test';
import assert from 'node:assert/strict';
import {PreviewRepository,SupabaseRepository} from '../src/api.mjs';
import {latestReleasedRevision} from '../src/content.mjs';
const sample={id:'test',kind:'chapter',title:'Titre',markdown:'# Initial',source_path:'CHAPTERS/01_test.md',number:'01',sort_order:0};
test('Saving creates history, does not overwrite the released version, rejects stale writes',async()=>{
 const repo=new PreviewRepository({documents:[sample]});const [first]=await repo.load();
 const v2=await repo.save({...sample,markdown:'# Nouvelle version'},first.current_version);
 const [second]=await repo.load();assert.equal(second.current_version,v2);assert.equal(second.published_version,first.current_version);assert.equal((await repo.history('test')).length,2);
 await assert.rejects(()=>repo.save(sample,first.current_version),/VERSION_CONFLICT/);
 await repo.release('test',v2,v2);assert.equal((await repo.load())[0].published_version,v2);
 await repo.release('test',first.current_version,v2);assert.equal((await repo.load())[0].published_version,first.current_version);
 await repo.release('test',null,v2);assert.equal((await repo.load())[0].published_version,null);
});
test('A chapter cannot release a version from another chapter',async()=>{
 const repo=new PreviewRepository({documents:[sample,{...sample,id:'other'}]});const docs=await repo.load();await assert.rejects(()=>repo.release('test',docs[1].current_version,docs[0].current_version),/étrangère/);
});
test('Edition activation checks every version before updating any document',async()=>{
 const repo=new PreviewRepository({documents:[sample,{...sample,id:'annex',kind:'notice',source_path:'FRONT_MATTER/annex.md'}]});
 for(const d of await repo.load())await repo.save({...d,markdown:'# Revu'},d.current_version);
 const before=await repo.load();
 const plan=before.map(d=>({id:d.id,version:d.current_version,published:d.published_version}));
 await assert.rejects(()=>repo.publishEdition(plan.slice(0,1)),/VERSION_CONFLICT/);
 await assert.rejects(()=>repo.publishEdition([plan[0],{...plan[1],published:null}]),/VERSION_CONFLICT/);
 assert.deepEqual((await repo.load()).map(d=>d.published_version),before.map(d=>d.published_version));
 assert.equal(await repo.publishEdition(plan),2);
 assert.deepEqual((await repo.load()).map(d=>d.published_version),plan.map(d=>d.version));
 assert.equal(await repo.publishEdition(plan.map(v=>({...v,published:v.version}))),0);
 assert.equal((await repo.history('test')).length,2);
 repo.role='reviewer';
 await assert.rejects(()=>repo.publishEdition(plan),/Administration requise/);
});
test('Edition activation calls the authenticated RPC with the full reviewed snapshot',async()=>{
 const repo=new SupabaseRepository({supabaseUrl:'https://abc.supabase.co',supabasePublishableKey:'public'});
 const plan=[{id:'test',version:'draft-a',published:'old-a'},{id:'annex',version:'draft-b',published:null}];
 repo.request=async(path,options)=>{
   assert.equal(path,'/rest/v1/rpc/guide_publish_edition');
   assert.deepEqual(options,{method:'POST',body:{p_versions:plan}});
   return 2;
 };
 assert.equal(await repo.publishEdition(plan),2);
});
test('Reviewer reloads a consistent catalogue if a release changes between requests',async()=>{
 const repo=new SupabaseRepository({supabaseUrl:'https://abc.supabase.co',supabasePublishableKey:'public'});
 repo.role='reviewer';
 let catalogReads=0;
 repo.request=async path=>{
   if(path.includes('guide_documents')){
     const prefix=++catalogReads===1?'old':'new';
     return ['test','annex'].map(id=>({...sample,id,published_version:prefix+'-'+id}));
   }
   if(path.includes('old-'))return [];
   return ['test','annex'].map(id=>({id:'new-'+id,title:'Version diffusée',markdown:'# Revu'}));
 };
 const edition=await repo.load();
 assert.equal(catalogReads,2);
 assert.deepEqual(edition.map(d=>[d.id,d.markdown]),[['test','# Revu'],['annex','# Revu']]);
});
test('Supabase requests send the access token, never save secrets in browser storage',async()=>{
 const old=global.fetch;const calls=[];
 global.fetch=async(url,options)=>{calls.push({url,options});return new Response(JSON.stringify(url.includes('token?')?{access_token:'access',refresh_token:'refresh',expires_in:3600,user:{id:'uid'}}:[{role:'admin'}]),{status:200});};
 try{const repo=new SupabaseRepository({supabaseUrl:'https://abc.supabase.co',supabasePublishableKey:'sb_publishable_demo'});await repo.login('author@example.org','password');assert.equal(repo.role,'admin');assert.equal(calls[1].options.headers.Authorization,'Bearer access');assert.equal(calls[0].options.headers.Authorization,undefined);await repo.logout();assert.equal(repo.session,null);}finally{global.fetch=old;}
});

test('Home edition date stays on released text while admin reads a newer draft',async()=>{
 const published={id:'released',created_at:'2026-10-16T10:00:00Z',markdown:'# Published'},draft={id:'draft',created_at:'2026-10-17T10:00:00Z',markdown:'# Draft'};
 const doc={...sample,current_version:'draft',published_version:'released',updated_at:'2026-10-17T12:00:00Z'};
 const repo=new SupabaseRepository({supabaseUrl:'https://abc.supabase.co',supabasePublishableKey:'public'}),calls=[];
 repo.request=async path=>{calls.push(path);return path.includes('guide_documents')?[doc]:path.includes('select=id,created_at')?[{id:published.id,created_at:published.created_at}]:path.includes('in.(draft)')?[draft]:[published];};
 repo.role='admin';const admin=await repo.load();assert.equal(admin[0].markdown,'# Draft');assert.equal(latestReleasedRevision(admin),'2026-10-16T10:00:00.000Z');assert.equal(calls.length,3);
 calls.length=0;repo.role='reviewer';const reviewer=await repo.load();assert.equal(reviewer[0].markdown,'# Published');assert.equal(latestReleasedRevision(reviewer),latestReleasedRevision(admin));assert.equal(calls.length,2);
});
test('Edition date ignores unpublished documents and unknown dates instead of inventing today',()=>{
 assert.equal(latestReleasedRevision([{published_version:null,published_version_created_at:'2026-10-18T00:00:00Z'},{published_version:'x',published_version_created_at:'invalid'}]),null);
 assert.equal(latestReleasedRevision([{published_version:'x',published_version_created_at:'2026-10-15T00:00:00Z'},{published_version:'y',published_version_created_at:'2026-10-16T00:00:00Z'}]),'2026-10-16T00:00:00.000Z');
});

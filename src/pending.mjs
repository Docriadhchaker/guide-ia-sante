import {escapeHTML as esc} from './content.mjs';

export function pendingReviewersPanel(){
  return `<section class="members-panel pending-panel" aria-labelledby="pending-title"><div class="section-heading"><h2 id="pending-title">Comptes en attente</h2><button class="text-button" data-action="pending">Actualiser</button></div><p>Les personnes qui ont confirmé leur adresse email apparaissent ici. Vous choisissez à qui accorder l’accès au guide.</p><div id="pending-reviewers" aria-live="polite"><p class="muted">Chargement des comptes…</p></div></section>`;
}

const pendingLoads=new WeakMap();
export async function loadPendingReviewers(root,repo){
  if(!root||repo.role!=='admin')return;
  const load=Symbol();pendingLoads.set(root,load);
  root.innerHTML='<p class="muted">Chargement des comptes…</p>';
  let html;
  try{
    const rows=await repo.pending();
    html=repo.preview?'<p class="muted">Les inscriptions apparaîtront dans la version connectée du guide.</p>':rows.length?rows.map(person=>`<div class="member-row pending-row"><div><strong>${esc(person.email)}</strong><small>Email confirmé le ${esc(new Date(person.confirmed_at).toLocaleString('fr-FR',{dateStyle:'short',timeStyle:'short'}))}</small></div><button class="button secondary" data-grant="${esc(person.email)}" aria-label="Accorder l’accès à ${esc(person.email)}">Accorder l’accès</button></div>`).join(''):'<p class="muted">Aucun nouveau compte confirmé en attente.</p>';
  }catch(error){
    html=error.code==='PGRST202'?'<p class="notice">La liste des comptes en attente n’est pas encore activée. L’ajout par email reste disponible ci-dessous.</p>':'<p class="notice">Impossible de charger les comptes en attente. Cliquez sur « Actualiser » pour réessayer.</p>';
  }
  // Do not display personal data after navigation/logout or a newer refresh.
  if(root.isConnected&&repo.role==='admin'&&pendingLoads.get(root)===load)root.innerHTML=html;
}

const accountStatuses={
  reviewer:'Accès accordé',
  pending:'En attente d’accès',
  revoked:'Accès retiré',
  unconfirmed:'Adresse non confirmée',
  admin:'Administration'
};

function renderReviewerAccount(account){
  const {email,user_id:id,status,last_sign_in_at:lastSignIn,can_delete:canDelete,delete_block_reason:reason}=account;
  const lastSeen=lastSignIn
    ?'Dernière connexion le '+new Date(lastSignIn).toLocaleDateString('fr-FR')
    :'Aucune connexion enregistrée';
  const activity=typeof canDelete==='boolean'?'<small>'+esc(lastSeen)+'</small>':'';
  const revokeButton=status==='reviewer'
    ?`<button type="button" class="text-button" data-revoke="${esc(id)}">Retirer l’accès</button>`:'';
  const deleteButton=canDelete===true&&status!=='admin'
    ?`<button type="button" class="text-button danger" data-delete-reviewer="${esc(id)}" data-email="${esc(email)}">Supprimer le compte</button>`:'';
  return `<div class="member-row pending-row"><div><strong>${esc(email)}</strong><small>${esc(accountStatuses[status])}</small>${activity}${reason?`<small>${esc(reason)}</small>`:''}</div><div class="reviewer-account-actions">${revokeButton}${deleteButton}</div></div>`;
}

const accountLoads=new WeakMap();
export async function loadReviewerAccounts(root,repo){
  if(!root||repo.role!=='admin')return;
  const load=Symbol();
  accountLoads.set(root,load);
  root.innerHTML='<p class="muted">Chargement des comptes…</p>';
  let html;
  try{
    const accounts=await repo.reviewerAccounts();
    html=accounts.length?accounts.map(renderReviewerAccount).join(''):'<p class="muted">Aucun compte relecteur à afficher.</p>';
  }catch{
    html='<p class="notice">Impossible de charger les comptes. Réessayez avec « Afficher les comptes relecteurs ».</p>';
  }
  if(root.isConnected&&repo.role==='admin'&&accountLoads.get(root)===load)root.innerHTML=html;
}

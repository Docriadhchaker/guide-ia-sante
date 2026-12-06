import {marked} from '../vendor/marked.mjs';
import {escapeHTML, titleOf, validateMarkdown} from './content.mjs';

function selectionInBlock(article, range) {
  const blockOf=node=>(node.nodeType===1?node:node.parentElement)?.closest('[data-edit-block]');
  const block=blockOf(range.startContainer);
  if(!block||block!==blockOf(range.endContainer)||!article.contains(block))return null;
  const permalink=block.querySelector('.permalink');
  if(permalink&&range.intersectsNode(permalink))return null;
  const text=permalink?block.textContent.slice(0,-permalink.textContent.length):block.textContent;
  const prefix=range.cloneRange();
  prefix.selectNodeContents(block);
  prefix.setEnd(range.startContainer, range.startOffset);
  const start=prefix.toString().length, quote=range.toString(), end=start+quote.length;
  return quote.trim()&&text.slice(start,end)===quote?{index:Number(block.dataset.editBlock),text,start,end,quote}:null;
}

// The same visible word can occur in link destinations and in several places in a paragraph.
// Verify the position in rendered text before replacing any bytes in the source.
export function locatePassage(markdown, blocks, selection, page) {
  const block=blocks[selection?.index];
  if(!block)return null;
  const {text,start,end,quote}=selection;
  const source=markdown.slice(block.start,block.end);
  if(start===0&&end===text.length)return {...block,source,whole:true};
  const renderer=new marked.Renderer();
  renderer.html=token=>escapeHTML(token.text);
  const template=page.createElement('template');
  let marker='GUIDESELECTIONMARKER';
  while(source.includes(marker)||text.includes(marker))marker+='X';
  const expected=text.slice(0,start)+marker+text.slice(end);
  let match=null, seen=0;
  for(let offset=source.indexOf(quote);offset!==-1;offset=source.indexOf(quote,offset+1)){
    if(++seen>150)return null;
    template.innerHTML=marked.parseInline(source.slice(0,offset)+marker+source.slice(offset+quote.length),{renderer,gfm:true});
    if(template.content.textContent!==expected)continue;
    if(match)return null;
    match={start:block.start+offset,end:block.start+offset+quote.length,source:quote,whole:false,heading:block.heading};
  }
  return match;
}

export function mountPassageEditor({doc, article, renderArticle, save, dirty}) {
  const page=article.ownerDocument, stop=new AbortController();
  const bar=page.createElement('section');
  bar.className='passage-tools';
  bar.setAttribute('aria-label','Correction du document');
  bar.innerHTML=`<div class="passage-actions">
    <button class="button secondary" type="button" data-passage="replace" disabled>Remplacer la sélection</button>
    <button class="button" type="button" data-passage="save" disabled>Enregistrer le brouillon</button>
    <button class="text-button" type="button" data-passage="undo" disabled>Annuler la dernière correction</button>
  </div><p class="muted" role="status">Sélectionnez un mot, une phrase ou un paragraphe dans le texte.</p>`;
  article.before(bar);

  const dialog=page.createElement('dialog');
  dialog.className='passage-dialog';
  dialog.setAttribute('aria-labelledby','passage-dialog-title');
  dialog.innerHTML=`<form>
    <h2 id="passage-dialog-title">Remplacer le passage</h2>
    <blockquote class="passage-original"></blockquote>
    <label>Nouveau texte<textarea name="replacement" rows="5" required></textarea></label>
    <p class="muted passage-markdown" hidden>Le passage contient des liens ou de la mise en forme. Gardez leur syntaxe Markdown pour les conserver.</p>
    <div class="passage-actions">
      <button class="button" type="submit">Appliquer au texte</button>
      <button class="text-button" type="button" data-passage="cancel">Annuler</button>
    </div>
    <p class="muted" role="alert" hidden></p>
  </form>`;
  bar.after(dialog);

  const getButton=name=>bar.querySelector(`[data-passage="${name}"]`);
  const replace=getButton('replace'), saveButton=getButton('save'), undo=getButton('undo');
  const status=bar.querySelector('[role="status"]'), alert=dialog.querySelector('[role="alert"]');
  const input=dialog.querySelector('textarea');
  const changes=[];
  let saved=doc, draft=doc, blocks=renderArticle(doc), range=null, target=null, saving=false;
  const hasChanges=()=>draft.markdown!==saved.markdown||draft.title!==saved.title;
  const syncButtons=()=>{
    replace.disabled=saving||!range;
    saveButton.disabled=saving||!hasChanges();
    undo.disabled=saving||changes.length===0;
  };
  const redraw=()=>{
    const scrollY=page.defaultView.scrollY;
    range=null;
    page.getSelection()?.removeAllRanges();
    blocks=renderArticle(draft);
    dirty(hasChanges());
    syncButtons();
    page.defaultView.scrollTo({top:scrollY,behavior:'instant'});
  };
  const reportChanges=()=>{status.textContent=hasChanges()?'Corrections en attente d’enregistrement.':'Sélectionnez un mot, une phrase ou un paragraphe dans le texte.';};

  page.addEventListener('selectionchange',()=>{
    if(dialog.open)return;
    const selection=page.getSelection();
    if(!selection||selection.isCollapsed||selection.rangeCount!==1)return;
    const next=selection.getRangeAt(0);
    range=article.contains(next.startContainer)&&article.contains(next.endContainer)?next.cloneRange():null;
    syncButtons();
  },{signal:stop.signal});
  article.addEventListener('pointerdown',()=>{range=null;syncButtons();});
  replace.addEventListener('mousedown',event=>event.preventDefault());
  replace.onclick=()=>{
    const selected=range&&selectionInBlock(article,range);
    target=locatePassage(draft.markdown,blocks,selected,page);
    if(!target){
      status.textContent='Ce passage ne peut pas être repéré avec certitude. Essayez une sélection dans un seul paragraphe ou utilisez l’éditeur Markdown.';
      return;
    }
    dialog.querySelector('blockquote').textContent=selected.quote;
    dialog.querySelector('.passage-markdown').hidden=target.source===selected.quote;
    input.value=target.source;
    alert.hidden=true;
    dialog.showModal();
    input.select();
  };
  dialog.querySelector('[data-passage="cancel"]').onclick=()=>dialog.close();
  dialog.querySelector('form').onsubmit=event=>{
    event.preventDefault();
    const {start,end,source,heading,whole}=target;
    let replacement=input.value;
    if(source.replace(/\r\n?/g,'\n')===replacement){dialog.close();return;}
    if(!replacement.trim()||((heading||!whole)&&replacement.includes('\n'))){
      alert.textContent='Saisissez un remplacement sur une seule ligne pour un titre ou une sélection partielle.';
      if(!replacement.trim())alert.textContent='Saisissez le texte de remplacement.';
      alert.hidden=false;
      return;
    }
    if(draft.markdown.includes('\r\n'))replacement=replacement.replace(/\n/g,'\r\n');
    const markdown=draft.markdown.slice(0,start)+replacement+draft.markdown.slice(end);
    try{validateMarkdown(markdown,draft.source_path);}
    catch(error){alert.textContent=error.message;alert.hidden=false;return;}
    const title=titleOf(markdown,draft.title);
    changes.push(draft);
    draft={...draft,markdown,title:title!==titleOf(draft.markdown,draft.title)?title:draft.title};
    dialog.close();
    redraw();
    reportChanges();
  };
  undo.onclick=()=>{draft=changes.pop();redraw();reportChanges();};
  saveButton.onclick=async()=>{
    saving=true;
    syncButtons();
    status.textContent='Enregistrement du brouillon…';
    try{
      saved=draft=await save(draft);
      changes.length=0;
      if(!bar.isConnected)return;
      dirty(false);
      range=null;
      status.textContent=`Version ${draft.version_number} enregistrée en brouillon.`;
    }catch(error){
      status.textContent=/VERSION_CONFLICT/.test(error.message)
        ?'Une autre version a été enregistrée entre-temps. Vos corrections restent affichées ici. Copiez-les avant de recharger le document.'
        :error.message||'Impossible d’enregistrer le brouillon.';
    }finally{
      saving=false;
      syncButtons();
    }
  };
  return ()=>{stop.abort();if(dialog.open)dialog.close();};
}

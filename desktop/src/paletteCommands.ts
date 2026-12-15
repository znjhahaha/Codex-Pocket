/** What the command palette lists and how a typed word finds it. Nothing here touches the window. */
export interface PaletteEntry {id:string;group:string;title:string;hint?:string;keywords?:string;shortcut?:string;disabled?:boolean}

/**
 * The entries a query leaves, best first. Every word typed must be found in the title or the keywords; a title that
 * begins with the query comes before one that only holds it, and that before a match in the keywords alone. Entries
 * that tie keep the order they were given in, so an empty query is the list as written.
 */
export function rankCommands<T extends PaletteEntry>(entries:T[],query:string):T[] {
 const words=query.trim().toLowerCase().split(/\s+/).filter(Boolean);
 if(!words.length)return entries;
 const whole=words.join(' ');
 return entries.map((entry,index)=>{
  const title=entry.title.toLowerCase(),all=`${title} ${(entry.keywords||'').toLowerCase()}`;
  if(!words.every(word=>all.includes(word)))return null;
  return {entry,index,rank:title.startsWith(whole)?0:words.every(word=>title.includes(word))?1:2};
 }).filter(row=>row!==null).sort((a,b)=>a.rank-b.rank||a.index-b.index).map(row=>row.entry);
}

/** Where the highlight goes for a key: it wraps at both ends and steps over entries that cannot be run. */
export function movePaletteIndex(entries:PaletteEntry[],current:number,key:string):number {
 const usable=entries.map((entry,index)=>entry.disabled?-1:index).filter(index=>index>=0);
 if(!usable.length)return -1;
 if(key==='Home')return usable[0];
 if(key==='End')return usable[usable.length-1];
 const at=usable.indexOf(current);
 if(key==='ArrowDown')return usable[at<0?0:(at+1)%usable.length];
 if(key==='ArrowUp')return usable[at<0?usable.length-1:(at-1+usable.length)%usable.length];
 return current;
}

export type Shortcut={kind:'palette'}|{kind:'page';index:number}|{kind:'refresh'};
// Some Windows IMEs report 229 on the last key even after isComposing changes.
export function composing(event:KeyboardEvent){return event.isComposing||event.keyCode===229}
/**
 * The window's own shortcuts: Ctrl (or Command) with K, 1 to 4, or R. Alt and Shift leave the key to the system,
 * and nothing is taken while a field is being typed in except the palette itself.
 */
export function shortcutFor(event:{key:string;ctrlKey:boolean;metaKey:boolean;altKey:boolean;shiftKey:boolean},typing:boolean):Shortcut|null {
 if(!(event.ctrlKey||event.metaKey)||event.altKey||event.shiftKey)return null;
 const key=event.key.toLowerCase();
 if(key==='k')return {kind:'palette'};
 if(typing)return null;
 if(/^[1-4]$/.test(key))return {kind:'page',index:Number(key)-1};
 if(key==='r')return {kind:'refresh'};
 return null;
}

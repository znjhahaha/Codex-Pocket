import {useEffect,useMemo,useRef,useState} from 'react';
import {Search,type PocketIcon} from './PocketIcons';
import {Keys} from './ui';
import {composing,movePaletteIndex,rankCommands,type PaletteEntry} from './paletteCommands';

export interface PaletteCommand extends PaletteEntry {icon:PocketIcon;run:()=>void}

/**
 * Everything the window can do, found by typing. It opens over the page, takes the keyboard while it is open and
 * gives the focus back to where it was when it closes.
 */
export function CommandPalette({commands,onClose}:{commands:PaletteCommand[];onClose:()=>void}) {
 const [query,setQuery]=useState('');
 const shown=useMemo(()=>rankCommands(commands,query),[commands,query]);
 const [active,setActive]=useState(()=>movePaletteIndex(commands,-1,'Home'));
 const input=useRef<HTMLInputElement>(null),list=useRef<HTMLDivElement>(null);
 useEffect(()=>{const previous=document.activeElement as HTMLElement|null;input.current?.focus();return()=>previous?.focus()},[]);
 // A new query starts at its best match; a list that only refreshed keeps the highlight where it is.
 useEffect(()=>{setActive(movePaletteIndex(shown,-1,'Home'))},[query]);
 useEffect(()=>{list.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({block:'nearest'})},[active]);
 const run=(command?:PaletteCommand)=>{if(!command||command.disabled)return;onClose();command.run()};
 const keys=(event:React.KeyboardEvent)=>{
  if(composing(event.nativeEvent))return;
  if(['ArrowDown','ArrowUp','Home','End'].includes(event.key)){
   // Home and End move the caret while there is text to move in.
   if((event.key==='Home'||event.key==='End')&&query)return;
   event.preventDefault();setActive(movePaletteIndex(shown,active,event.key));
  }else if(event.key==='Enter'){event.preventDefault();run(shown[active])}
  else if(event.key==='Tab')event.preventDefault();
  else if(event.key==='Escape'){event.preventDefault();event.stopPropagation();onClose()}
 };
 return <div className="overlay palette-overlay" onClick={onClose}>
  <section className="palette" role="dialog" aria-modal="true" aria-label="命令面板" onClick={event=>event.stopPropagation()} onKeyDown={keys}>
   <div className="palette-field"><Search size={18}/>
    <input ref={input} role="combobox" aria-expanded="true" aria-controls="palette-list" aria-autocomplete="list"
     aria-activedescendant={active>=0&&shown[active]?`palette-${shown[active].id}`:undefined}
     aria-label="搜索操作" placeholder="搜索操作，或输入页面名称" value={query} onChange={event=>setQuery(event.target.value)} autoComplete="off" spellCheck={false}/>
    <Keys combo="Esc"/></div>
   <div className="palette-list" id="palette-list" role="listbox" aria-label="操作" ref={list}>
    {shown.map((command,index)=><div key={command.id}>
     {(index===0||shown[index-1].group!==command.group)&&<div className="palette-group" role="presentation">{command.group}</div>}
     <div id={`palette-${command.id}`} role="option" aria-selected={index===active} aria-disabled={command.disabled||undefined}
      className={`palette-item${index===active?' active':''}`} onMouseMove={()=>{if(!command.disabled&&index!==active)setActive(index)}} onClick={()=>run(command)}>
      <span className="palette-icon"><command.icon size={17}/></span>
      <span className="palette-copy"><strong>{command.title}</strong>{command.hint&&<small>{command.hint}</small>}</span>
      {command.shortcut&&<Keys combo={command.shortcut}/>}
     </div></div>)}
    {!shown.length&&<div className="palette-empty" role="status">没有找到“{query.trim()}”。试试“配对”“更新”或“主题”。</div>}
   </div>
   <div className="palette-foot" aria-hidden="true"><span><Keys combo="↑ ↓"/>选择</span><span><Keys combo="Enter"/>执行</span><span><Keys combo="Ctrl K"/>随时打开</span></div>
  </section>
 </div>;
}

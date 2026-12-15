import {useLayoutEffect,useRef,type ReactNode} from 'react';
import {composing,shortcutFor} from './paletteCommands';
import type {PocketIcon} from './PocketIcons';

/** A confirmation owns the keyboard until dismissed, including when focus is on a disabled button. */
export function useModalKeyboard(open:boolean,dismiss:()=>void){
 const close=useRef(dismiss);close.current=dismiss;
 const dialog=useRef<HTMLElement>(null);
 useLayoutEffect(()=>{
  const modal=dialog.current;
  if(!open||!modal)return;
  const previous=document.activeElement as HTMLElement|null;
  const targets=()=>Array.from(modal.querySelectorAll<HTMLElement>('button:not(:disabled),a[href],input:not(:disabled),[tabindex="0"]'));
  targets()[0]?.focus();
  const trap=(event:KeyboardEvent)=>{
   const dialogs=document.querySelectorAll('.modal[role="dialog"]');
   if(composing(event)||dialogs[dialogs.length-1]!==modal)return;
   if(event.key==='Escape'||shortcutFor(event,false)){
    event.preventDefault();event.stopPropagation();
    if(event.key==='Escape')close.current();
   }else if(event.key==='Tab'){
    const nodes=targets(),first=nodes[0],last=nodes[nodes.length-1];
    if(!first){event.preventDefault();return}
    if(!modal.contains(document.activeElement)||document.activeElement===(event.shiftKey?first:last)){
     event.preventDefault();(event.shiftKey?last:first).focus();
    }
   }
  };
  window.addEventListener('keydown',trap,true);
  return()=>{window.removeEventListener('keydown',trap,true);previous?.focus({preventScroll:true})};
 },[open]);
 return dialog;
}

/** The parts every page of the management window is built from. */
export function Button({children,onClick,disabled=false,primary=false,icon:Icon}:{children:ReactNode;onClick:()=>void;disabled?:boolean;primary?:boolean;icon?:PocketIcon}){
 return <button className={primary?'button primary':'button'} disabled={disabled} onClick={onClick}>{Icon&&<Icon size={17}/>}<span>{children}</span></button>;
}
export function Status({good,children}:{good?:boolean;children:ReactNode}){return <span className={`status ${good?'good':''}`}><i/>{children}</span>}
export function PocketMark({size=26}:{size?:number}){
 return <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.55" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true"><path d="M6 5.5v9.3q0 1.6 1.5 2.4l4.5 2.4 4.5-2.4q1.5-.8 1.5-2.4V5.5M9 7.8l3 2.7L9 13.2m4.5 0h2.2"/></svg>;
}
export function Section({title,action,children}:{title:string;action?:ReactNode;children:ReactNode}){
 return <section className="section"><div className="section-heading"><h2>{title}</h2>{action}</div>{children}</section>;
}
export function SettingRow({icon:Icon,title,description,children}:{icon:PocketIcon;title:string;description:string;children:ReactNode}){
 return <div className="setting-row"><span className="setting-icon"><Icon size={20}/></span><div className="setting-copy"><strong>{title}</strong><p>{description}</p></div>{children}</div>;
}
/** A key as it is printed on a keyboard. */
export function Keys({combo}:{combo:string}){return <span className="keys" aria-hidden="true">{combo.split(' ').map(key=><kbd key={key}>{key}</kbd>)}</span>}
/**
 * One of the quick actions on the overview. Its name for assistive technology is the title alone: the line under it
 * says what state the thing is in and changes with it.
 */
export function ActionTile({icon:Icon,title,hint,onClick,disabled=false}:{icon:PocketIcon;title:string;hint:string;onClick:()=>void;disabled?:boolean}){
 return <button className="action-tile" aria-label={title} disabled={disabled} onClick={onClick}><span className="action-icon"><Icon size={19}/></span><span className="action-copy"><strong>{title}</strong><small>{hint}</small></span></button>;
}

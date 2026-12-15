import {useCallback,useEffect,useRef,useState} from 'react';
import {createPortal} from 'react-dom';
import {invoke} from '@tauri-apps/api/core';
import {DeleteOutline,FolderOpen,RefreshCw} from './PocketIcons';
import {useModalKeyboard} from './ui';
import {storageBytes,storageBlockedReason,readPendingStorageClean,savePendingStorageClean,type AssistantStorage,type StorageCleanRequest,type StorageCleanResult} from './storageManagement';
import './StorageManagementPanel.css';

export function StorageManagementPanel({disabled=false}:{disabled?:boolean}) {
 const [data,setData]=useState<AssistantStorage|null>(null),[loading,setLoading]=useState(false),[cleaning,setCleaning]=useState(false);
 const [selected,setSelected]=useState<string[]>([]),[cache,setCache]=useState(false),[confirm,setConfirm]=useState<StorageCleanRequest|null>(null);
 const [error,setError]=useState(''),[result,setResult]=useState<StorageCleanResult|null>(null);
 const pending=useRef<StorageCleanRequest|null>(readPendingStorageClean()),alive=useRef(true),reading=useRef(false);
 const refresh=useCallback(async()=>{
  if(reading.current)return;
  reading.current=true;setLoading(true);setError('');
  try{
   const next=await invoke<AssistantStorage>('assistant_storage_read');
   if(alive.current){setData(next);setSelected(ids=>ids.filter(id=>next.conversations.some(c=>c.id===id&&c.canDelete)))}
  }catch(e){if(alive.current)setError(message(e,'无法读取存储信息，请检查电脑后台后重试。'))}
  finally{reading.current=false;if(alive.current)setLoading(false)}
 },[]);
 useEffect(()=>{alive.current=true;return()=>{alive.current=false}},[]);
 useEffect(()=>{if(!disabled&&!data)void refresh()},[disabled,data,refresh]);
 const locked=disabled||loading||cleaning;
 const dialog=useModalKeyboard(!!confirm,()=>{if(!cleaning)setConfirm(null)});
 const selectedRows=data?.conversations.filter(c=>selected.includes(c.id))??[];
 const requestClean=()=>{
  if(pending.current){setConfirm(pending.current);return}
  const request={commandId:crypto.randomUUID(),conversationIds:selectedRows.filter(c=>c.canDelete).map(c=>c.id),cache:cache&&data?.cache.canClean===true};
  if(request.cache||request.conversationIds.length)setConfirm(request);
 };
 const clean=async()=>{
  if(!confirm||cleaning)return;
  const request=confirm;setCleaning(true);setError('');setResult(null);
  try{
   savePendingStorageClean(request);pending.current=request;
   const next=await invoke<StorageCleanResult>('assistant_storage_clean',{request});
   if(next.commandId!==request.commandId)throw new Error('清理回执与当前操作不一致，请重试核对。');
   savePendingStorageClean(null);
   if(alive.current){setResult(next);setSelected([]);setCache(false);setConfirm(null)}
   pending.current=null;
   await refresh();
  }catch(e){if(alive.current){setError(message(e,'尚未确认清理结果。可以刷新查看，或重试同一次操作。'));setConfirm(null)}}
  finally{if(alive.current)setCleaning(false)}
 };
 return <section className="section storage-panel" aria-label="Pocket 存储管理">
  <div className="section-heading"><h2><FolderOpen size={18}/>存储管理</h2><button className="button" disabled={locked} onClick={()=>void refresh()}><RefreshCw size={16}/>{loading?'正在读取':'刷新占用'}</button></div>
  {error&&<p className="storage-error" role="alert">{error}</p>}
  {!error&&pending.current&&<p className="panel-intro">上次清理尚未确认。点击“重试同一次清理”可按原操作核对结果。</p>}
  {result&&<div className="storage-result" role="status">
   已清理 {result.deletedConversationIds.length} 个 Pocket 对话、{result.cache.deletedCount} 个缓存文件。
   {result.freedDiskBytes!=null?` 实际释放 ${storageBytes(result.freedDiskBytes)}。`:' 实际释放空间尚未测得。'}
   {result.skipped.length>0&&<p>{result.skipped.length} 个对话未清理：{result.skipped.map(item=>`${data?.conversations.find(c=>c.id===item.id)?.title||'对话'}（${storageBlockedReason(item.reason)}）`).join('、')}。</p>}
   {result.cache.skippedReason&&<p>缓存：{storageBlockedReason(result.cache.skippedReason)}。</p>}
  </div>}
  {!data?<p className="panel-intro">{loading?'正在读取 Pocket 数据占用…':'开启电脑后台后，可以查看缓存与旧对话。'}</p>:<>
   <div className="storage-folder"><span>新会话默认文件夹</span><code>{data.defaultFolder}</code></div>
   <div className="storage-summary">
    <div><span>共享记录数据库</span><strong>{storageBytes(data.sharedDatabase.diskBytes)}</strong><small>内容长度 {storageBytes(data.sharedDatabase.fileBytes)}</small></div>
    <div><span>可重建缓存</span><strong>{storageBytes(data.cache.diskBytes)}</strong><small>{data.cache.count} 个文件 · 内容长度 {storageBytes(data.cache.fileBytes)}</small></div>
   </div>
   <div className="storage-list-heading"><h3>对话资料</h3><span>{data.conversations.length} 个对话</span></div>
   {data.conversations.length===0?<p className="panel-intro">还没有 Pocket 对话资料。</p>:<ul className="storage-conversations">
    {data.conversations.map(conversation=><li key={conversation.id}>
     <label><input type="checkbox" aria-label={`选择 ${conversation.title}`} checked={selected.includes(conversation.id)} disabled={locked||!conversation.canDelete||pending.current!==null} onChange={e=>setSelected(ids=>e.target.checked?[...ids,conversation.id]:ids.filter(id=>id!==conversation.id))}/>
      <span className="storage-conversation-copy"><strong>{conversation.title}</strong><code>{conversation.storagePath||conversation.folder||'Pocket 原有共享记录'}</code><small>{conversation.legacy?'原有共享记录 · ':''}记录内容 {storageBytes(conversation.recordBytes)} · 资料文件 {storageBytes(conversation.fileBytes)}</small>{!conversation.canDelete&&<small className="storage-blocked">{storageBlockedReason(conversation.blockedReason)}</small>}</span>
     </label><span className="storage-conversation-size">{storageBytes(conversation.diskBytes)}{conversation.updatedAtMs>0&&<small>{new Date(conversation.updatedAtMs).toLocaleDateString('zh-CN')}</small>}</span>
    </li>)}
   </ul>}
   <div className="storage-actions"><label><input type="checkbox" checked={cache} disabled={locked||!data.cache.canClean||pending.current!==null} onChange={e=>setCache(e.target.checked)}/>同时清理可重建缓存</label><button className="button" disabled={locked||(!pending.current&&!selected.length&&(!cache||!data.cache.canClean))} onClick={requestClean}><DeleteOutline size={17}/>{pending.current?'重试同一次清理':'清理所选'}</button></div>
   {!data.cache.canClean&&<p className="panel-intro">{data.cache.count===0?'目前没有可清理的缓存。':`缓存：${storageBlockedReason(data.cache.blockedReason)}。`}</p>}
   <p className="panel-intro">清理所选对话会移除 Pocket 里的消息、附件和成果。Codex 原生历史与项目文件保留；共享数据库的记录内容大小不等于可释放空间。</p>
  </>}
  {confirm&&createPortal(<div className="overlay"><section ref={dialog} className="modal confirmation storage-confirm" role="dialog" aria-modal="true" aria-labelledby="storage-confirm-title">
   <h2 id="storage-confirm-title">清理所选 Pocket 数据？</h2>
   {confirm.conversationIds.length>0&&<ul>{confirm.conversationIds.map(id=><li key={id}>{data?.conversations.find(c=>c.id===id)?.title||id}</li>)}</ul>}
   {confirm.cache&&<p>同时删除当前可重建的缓存文件。</p>}
   <p>对话消息、附件和成果删除后无法从 Pocket 恢复。仍在运行或等待处理的对话会跳过。</p>
   <div className="modal-actions"><button className="button" disabled={cleaning} onClick={()=>setConfirm(null)}>取消</button><button className="button primary" disabled={locked} onClick={()=>void clean()}>{cleaning?'正在清理':'确认清理'}</button></div>
  </section></div>,document.body)}
 </section>;
}
function message(error:unknown,fallback:string):string {
 return typeof error==='object'&&error!==null&&'message' in error&&typeof error.message==='string'?error.message:fallback;
}

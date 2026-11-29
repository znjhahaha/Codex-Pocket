export interface StoredConversation {
 id:string; title:string; folder:string|null; storagePath:string|null; legacy:boolean;
 recordBytes:number; fileBytes:number; diskBytes:number|null; updatedAtMs:number;
 canDelete:boolean; blockedReason:string|null;
}
export interface AssistantStorage {
 root:string; defaultFolder:string;
 cache:{count:number;fileBytes:number;diskBytes:number|null;canClean:boolean;blockedReason:string|null};
 sharedDatabase:{fileBytes:number;diskBytes:number|null};
 conversations:StoredConversation[]; nativeHistoryRetained:boolean;
}
export interface StorageCleanRequest {commandId:string;conversationIds:string[];cache:boolean}
export interface StorageCleanResult {
 commandId:string;deletedConversationIds:string[];skipped:{id:string;reason:string}[];
 removedRecordBytes:number;removedFileBytes:number;freedDiskBytes:number|null;
 cache:{deletedCount:number;removedFileBytes:number;freedDiskBytes:number|null;skippedReason:string|null};
 nativeHistoryRetained:boolean;
}
const pendingKey='pocket.storage.pending';
export function readPendingStorageClean():StorageCleanRequest|null {
 try {
  const value=JSON.parse(localStorage.getItem(pendingKey)||'null') as Partial<StorageCleanRequest>|null;
  return value&&typeof value.commandId==='string'&&value.commandId.length>0&&value.commandId.length<=256&&
   typeof value.cache==='boolean'&&Array.isArray(value.conversationIds)&&value.conversationIds.length<=256&&
   value.conversationIds.every(id=>typeof id==='string'&&id.length>0&&id.length<=256)?value as StorageCleanRequest:null;
 } catch {return null}
}
export function savePendingStorageClean(value:StorageCleanRequest|null) {
 if(value)localStorage.setItem(pendingKey,JSON.stringify(value));else localStorage.removeItem(pendingKey);
}
export function storageBytes(value:number|null|undefined):string {
 if(value==null||!Number.isFinite(value)||value<0)return '未取得磁盘占用';
 if(value<1024)return `${value} B`;
 const units=['KB','MB','GB','TB'];let size=value/1024,index=0;
 while(size>=1024&&index<units.length-1){size/=1024;index++}
 return `${size.toLocaleString('zh-CN',{maximumFractionDigits:1})} ${units[index]}`;
}
export function storageBlockedReason(reason:string|null|undefined):string {
 switch(reason){
  case 'running':case 'active_operation':case 'active_task':return '仍有任务运行中';
  case 'queued':case 'queued_input':return '仍有消息或任务排队';
  case 'pending_confirmation':case 'unknown':case 'unconfirmed':return '仍有结果待核对';
  case 'waiting_input':case 'waiting_approval':return '仍有问题或审批待处理';
  case 'running_or_waiting':return '仍有任务运行或等待回答';
  case 'unfinished_task':return '仍有关联任务未结束';
  case 'scheduled_work':return '仍有关联的定时任务';
  case 'pending_delivery':return '仍有消息待送达';
  case 'referenced_by_other_conversation':return '仍被其他对话引用';
  case 'retained_worktree':return '仍有关联的工作树';
  case 'storage_ownership_unverified':return '资料目录包含无法确认归属的文件';
  case 'material_cleanup_pending':return '部分资料暂未清理，请刷新后重试';
  case 'conversation_not_found':return '对话已不存在';
  case 'active_schedule':case 'scheduled':return '仍有关联的定时任务';
  case 'default_conversation':return '默认助理对话';
  case 'in_use':return '文件仍在使用中';
  case 'cache_in_use_or_unverified':return '缓存仍被使用或尚未确认可以重建';
  case 'cache_file_busy':return '缓存文件正在使用，稍后可以重试';
  default:return '当前不可清理，刷新后查看';
 }
}

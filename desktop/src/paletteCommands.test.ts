import {describe,expect,it} from 'vitest';
import {movePaletteIndex,rankCommands,shortcutFor,type PaletteEntry} from './paletteCommands';
import {activitySummary} from './domain';

const entries:PaletteEntry[]=[
 {id:'page-diagnosis',group:'前往',title:'更新与修复',keywords:'update 诊断 修复 版本'},
 {id:'pair',group:'操作',title:'配对新手机',keywords:'pair qr 扫码 添加设备'},
 {id:'updates',group:'操作',title:'检查更新',keywords:'update 升级 版本'},
 {id:'export',group:'操作',title:'导出诊断',keywords:'diagnostics 日志',disabled:true},
 {id:'theme-dark',group:'外观',title:'深色主题',keywords:'theme dark'},
];
const ids=(rows:PaletteEntry[])=>rows.map(row=>row.id);

describe('command palette',()=>{
 it('lists everything as written until something is typed',()=>{
  expect(rankCommands(entries,'')).toBe(entries);
  expect(rankCommands(entries,'   ')).toBe(entries);
 });
 it('puts a title that begins with the query before one that holds it, and keywords last',()=>{
  // "更新" begins one title, sits inside another, and "update" is only a keyword of both.
  expect(ids(rankCommands(entries,'更新'))).toEqual(['page-diagnosis','updates']);
  expect(ids(rankCommands(entries,'诊断'))).toEqual(['export','page-diagnosis']);
  expect(ids(rankCommands(entries,'UPDATE'))).toEqual(['page-diagnosis','updates']);
 });
 it('needs every word typed and finds none for a word nothing has',()=>{
  expect(ids(rankCommands(entries,'update 升级'))).toEqual(['updates']);
  expect(rankCommands(entries,'不存在的操作')).toEqual([]);
 });
 it('moves the highlight round both ends and over what cannot be run',()=>{
  expect(movePaletteIndex(entries,-1,'Home')).toBe(0);
  expect(movePaletteIndex(entries,2,'ArrowDown')).toBe(4);
  expect(movePaletteIndex(entries,4,'ArrowDown')).toBe(0);
  expect(movePaletteIndex(entries,0,'ArrowUp')).toBe(4);
  expect(movePaletteIndex(entries,4,'ArrowUp')).toBe(2);
  expect(movePaletteIndex(entries,1,'End')).toBe(4);
  expect(movePaletteIndex([entries[3]],-1,'Home')).toBe(-1);
  expect(movePaletteIndex(entries,1,'a')).toBe(1);
 });
});

describe('window shortcuts',()=>{
 const key=(k:string,more:Partial<{ctrlKey:boolean;metaKey:boolean;altKey:boolean;shiftKey:boolean}>={})=>({key:k,ctrlKey:true,metaKey:false,altKey:false,shiftKey:false,...more});
 it('takes Ctrl with K, a page number or R',()=>{
  expect(shortcutFor(key('k'),false)).toEqual({kind:'palette'});
  expect(shortcutFor(key('K',{ctrlKey:false,metaKey:true}),false)).toEqual({kind:'palette'});
  expect(shortcutFor(key('3'),false)).toEqual({kind:'page',index:2});
  expect(shortcutFor(key('r'),false)).toEqual({kind:'refresh'});
 });
 it('leaves everything else to the system',()=>{
  expect(shortcutFor(key('5'),false)).toEqual({kind:'page',index:4});
  expect(shortcutFor(key('6'),false)).toBeNull();
  expect(shortcutFor(key('k',{ctrlKey:false}),false)).toBeNull();
  expect(shortcutFor(key('r',{shiftKey:true}),false)).toBeNull();
  expect(shortcutFor(key('1',{altKey:true}),false)).toBeNull();
 });
 it('opens the palette from a field but does not turn the page under what is being typed',()=>{
  expect(shortcutFor(key('k'),true)).toEqual({kind:'palette'});
  expect(shortcutFor(key('2'),true)).toBeNull();
  expect(shortcutFor(key('r'),true)).toBeNull();
 });
});

describe('what Codex is doing',()=>{
 it('says how many tasks run and how many answers are waited for',()=>{
  expect(activitySummary({activeTurns:2,pendingQuestions:1})).toEqual({known:true,running:true,line:'Codex 正在运行 2 个任务',waiting:'1 项等待你确认'});
  expect(activitySummary({activeTurns:0,pendingQuestions:0})).toEqual({known:true,running:false,line:'Codex 空闲，没有任务在运行',waiting:''});
 });
 it('claims nothing, not even idleness, when the helper could not count',()=>{
  for(const unverified of [undefined,null,{activeTurns:null},{},{activeTurns:null,observedTurns:0}])expect(activitySummary(unverified)).toEqual({known:false,running:false,line:'',waiting:''});
 });
 it('says work that was seen even where not every runtime could be verified',()=>{
  expect(activitySummary({activeTurns:null,observedTurns:1,pendingQuestions:0})).toEqual({known:true,running:true,line:'Codex 正在运行 1 个任务',waiting:''});
  expect(activitySummary({activeTurns:0,observedTurns:3}).running).toBe(false);
 });
});

/**
 * 同步冲突闸门（SyncGuard）里 versions_json → TodoContent 的纯重建逻辑。
 * 不 import 任何系统 API；SyncGuard 负责 preferences 读写与 SyncLedger 判定。
 *
 * 该内容只用于 SyncLedger.conflicts() 的向量冲突判断，不参与落账/写日历/发布。
 * 重建时补上 allDay（缺省/坏值按 false，不抛），与其它 TodoContent 构造点一致。
 */
import { TodoContent, KIND_BELLNOTE } from './SyncModels';

export class GuardContent {
  title: string = '';
  startMillis: number = 0;
  durationMinutes: number = 0;
  note: string | null = null;
  repeat: string = 'NONE';
  present: boolean = true;
  /** 旧记录可能没有这一列：缺省/坏值都按 false，不拒绝旧数据。 */
  allDay?: boolean;
}

export function guardTodoContent(s: GuardContent): TodoContent {
  const c = new TodoContent();
  c.title = s.title;
  c.startMillis = s.startMillis;
  c.durationMinutes = s.durationMinutes;
  c.note = s.note;
  c.repeat = s.repeat;
  c.present = s.present;
  c.kind = KIND_BELLNOTE;
  c.allDay = s.allDay === true;
  return c;
}

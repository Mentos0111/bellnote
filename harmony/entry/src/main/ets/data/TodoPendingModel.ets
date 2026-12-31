/**
 * pending 待办写操作（todo_pending_ops）item 的纯校验。
 * 不 import 任何系统 API；TodoOps 负责 preferences 读写，这里只决定「这条 pending 还能不能用」。
 *
 * 约定（鸿蒙易错清单第 1 条：坏数据 ≠ 空）：
 * - item 的 allDay 缺省 = 旧记录，按 false 兼容，不因缺字段拒绝旧数据；
 * - item 的 allDay 存在但不是 boolean（字符串/数字/null 等）= 坏记录，整份 pending 判失败（fail-closed）；
 * - 其余必填字段类型校验保持原样。
 */
import { TodoItem } from '../model/TodoModel';

export function isTodoItemLike(v: TodoItem | null): boolean {
  if (v === null || v === undefined || typeof v !== 'object') {
    return false;
  }
  if (!(typeof v.title === 'string' && typeof v.startMillis === 'number' &&
    typeof v.durationMinutes === 'number' && typeof v.note === 'string' && typeof v.repeat === 'string' &&
    typeof v.id === 'string')) {
    return false;
  }
  if (v.allDay !== undefined && typeof v.allDay !== 'boolean') {
    return false;
  }
  return true;
}

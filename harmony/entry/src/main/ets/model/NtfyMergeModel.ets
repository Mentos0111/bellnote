/**
 * 鸿蒙 ntfy 补写命中已有待办时的纯逻辑（不依赖 @kit.*，Node 类型剥离可直接实跑）。
 *
 * 推送解析器只认标题/开始时间/时长/备注，不产生重复信息。
 * 命中已有待办时：更新 item 的重复值沿用已有项，不能固定写「不重复」把原有重复清掉；
 * 「内容是否没变」按真正要写入的内容比较，避免重复项被无意义地每次更新。
 * 新建待办的重复值仍是「不重复」，由调用方（NtfyReceive）负责。
 */
export const NTFY_DEFAULT_REPEAT: string = '不重复';

/** 命中已有待办时，更新 item 应写入的重复值。 */
export function ntfyUpdateRepeat(existingRepeat: string): string {
  // 沿用已有待办的重复规则；旧数据为空时才回落到「不重复」。
  const trimmed = existingRepeat.trim();
  return trimmed.length > 0 ? trimmed : NTFY_DEFAULT_REPEAT;
}

/** 已有待办与实际要写入的内容是否完全一致（一致才跳过，不写日历/账本）。 */
export function ntfyContentSame(
  existingTitle: string, existingStartMillis: number, existingDurationMinutes: number,
  existingNote: string, existingRepeat: string,
  parsedTitle: string, parsedStartMillis: number, parsedDurationMinutes: number, parsedNote: string
): boolean {
  const updateRepeat = ntfyUpdateRepeat(existingRepeat);
  return existingTitle === parsedTitle &&
    existingStartMillis === parsedStartMillis &&
    existingDurationMinutes === parsedDurationMinutes &&
    existingNote === parsedNote &&
    existingRepeat === updateRepeat;
}

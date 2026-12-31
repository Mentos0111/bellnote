package com.bellnote.sync

import java.net.URLDecoder
import java.net.URLEncoder

/**
 * 同步空间的「空间文档」：空间名 + 设备名单/角色 + 每条事项的同步设置（创建者 / 是否同步 / 发给谁）。
 *
 * 这是纯 JVM 模型，随加密快照（SyncSnapshot v3）一起走；不包含任何待办正文（只有随机 todoId）。
 * 合并规则（[SpaceDocMerge]）必须确定、可重复：同一批文档任意顺序合并结果一致（至少对角色/空间名/事项设置）。
 *
 * 权限边界：角色表以域主设备发布的文档为准 / 域主转让时由前任域主宣布；非域主设备只能公告自己的名字与
 * 自己创建/修改的事项设置；新设备一律先「待分配」，老设备（viaLegacy）先当成员，等域主分配。
 */
data class SpaceDevice(
    val deviceId: String,
    val name: String = "",
    val role: SyncRole = SyncRole.PENDING,
    /** 用旧配对码进来的老设备：等域主分配前先当成员（规则 G）。 */
    val viaLegacy: Boolean = false,
    val lastSyncAt: Long = 0L,
    /**
     * 这个显示名最后一次由谁在哪个文档 revision 定下（名字自己的版本，不是整份文档的 revision）。
     * 域主改名写 incoming 的新 revision；普通成员自改名沿用当前 revision（不升文档 revision）。
     * 合并自报名字时只比这个值，域主改别的东西把文档 revision 抬高不会误伤成员改名。
     * 旧文档没有这列时，解码按文档当前 revision 兜底（保守，不把历史旧快照当新名）。
     */
    val nameRev: Long = 0L,
    /**
     * 本设备是否支持「bellnote + allDay」传递（3.22.4 起的新能力）。
     * 由设备在发布的空间文档里自报；解码缺列按 false = 旧版，任何旧版在场时新版暂缓发送全天 bellnote 版本。
     */
    val allDaySync: Boolean = false
)

/**
 * 一条事项的同步元数据。
 * - creatorDevice：最早建立该事项的设备；老数据并列时归域主。
 * - policy：enabled=false 仅本机；targets=null 全部设备。
 * - rev/updatedBy：设置的最后修改序号与设备，合并时取新的（同一 rev 用设备号字典序定胜负，保证收敛）。
 */
data class EventMeta(
    val todoId: String,
    val creatorDevice: String = "",
    val policy: EventSyncPolicy = EventSyncPolicy.LOCAL_ONLY,
    val creatorLeft: Boolean = false,
    val rev: Long = 0L,
    val updatedBy: String = ""
)

/** 设备名：去首尾空白后 1～24 字，不含控制字符。 */
object SyncDeviceName {
    const val MAX_LENGTH = 24

    fun valid(raw: String): String? {
        val name = raw.trim()
        if (name.isEmpty() || name.length > MAX_LENGTH) return null
        if (name.any { it.isISOControl() }) return null
        return name
    }
}

/**
 * 空间文档。所有字段都是可合并的；[events] 只按随机 todoId 索引，不含标题/时间/备注。
 */
data class SpaceDoc(
    val name: String = "",
    val ownerDevice: String = "",
    val epoch: Int = 0,
    /** 迁移期：老空间没有任何「创立者」记录，各老设备都会临时自称域主；并列时取设备号最小的那个。 */
    val legacyClaim: Boolean = false,
    val devices: List<SpaceDevice> = emptyList(),
    val events: Map<String, EventMeta> = emptyMap(),
    /** 已主动退出的设备（退出方在停用前把这条公告发出去）；域主看到后应换锁。 */
    val leftDevices: Set<String> = emptySet(),
    /** 仅随快照传输：发布这份快照的设备号（用来判断它是不是域主）；合并后的本地文档清空。 */
    val publisher: String = "",
    /**
     * 受保护字段（空间名 / 域主 / 设备角色表 / 已退出名单 / legacyClaim）的单调版本号。
     * 域主每次改这些字段 +1；只有可信域主（或本地认可的前任域主）发布、且 revision 不低于本地的文档，
     * 才能改受保护字段。旧包/乱序重放因此不会把角色或空间名回退。
     */
    val revision: Long = 0,
    /**
     * 角色降级水位（B1-R）：某设备被降级时，记录它在降级前已经写到的最大 seq。
     * 只要版本 seq ≤ 水位，就是降级前任内合法历史（含删除墓碑），所有设备（含新设备）都必须接受；
     * seq > 水位 才是降级后新写的越权版本，按当前角色拒绝。缺省空 = 从没降级过。
     */
    val roleSeqCaps: Map<String, Long> = emptyMap(),
    /** B1-R8: during legacy migration, the stable owner named by a stable doc (wait for its own doc). */
    val stableOwner: String = "",
    /** B1-R9: revision of the stable doc that produced stableOwner (higher revision may supersede it). */
    val stableOwnerRev: Long = 0L
) {
    fun device(deviceId: String): SpaceDevice? = devices.firstOrNull { it.deviceId == deviceId }

    /** 本机在文档里的角色；不在名单里 = 待分配（刚用配对码加入、域主还没登记）。 */
    fun roleOf(deviceId: String): SyncRole =
        if (deviceId.isNotEmpty() && deviceId == ownerDevice) SyncRole.OWNER
        else device(deviceId)?.role ?: SyncRole.PENDING

    fun isOwner(deviceId: String): Boolean = deviceId.isNotEmpty() && deviceId == ownerDevice

    /** 「全部设备」里的设备：已分配角色（非待分配、未退出），含域主自己。 */
    fun assignedDevices(): Set<String> {
        val out = LinkedHashSet<String>()
        for (d in devices) {
            if (d.role != SyncRole.PENDING && d.deviceId !in leftDevices) out.add(d.deviceId)
        }
        // 域主即使暂时不在 devices 表里（老数据 / 刚迁移）也算已分配
        if (ownerDevice.isNotEmpty() && ownerDevice !in leftDevices) out.add(ownerDevice)
        return out
    }

    fun metaOf(todoId: String): EventMeta? = events[todoId]

    /**
     * 当前空间里参与同步的设备是否全都支持 bellnote+allDay。任何一台旧版（缺能力列）→ false。
     * 设备列表为空也按 false 保守处理；已退出设备不参与（它已拿不到新钥匙）。
     */
    fun allDevicesSupportBellnoteAllDay(): Boolean {
        if (devices.isEmpty()) return false
        for (d in devices) {
            if (d.deviceId !in leftDevices && !d.allDaySync) return false
        }
        if (ownerDevice.isNotEmpty() && device(ownerDevice) == null && ownerDevice !in leftDevices) return false
        return true
    }

    /** 事项的生效创建者：元数据为空（老数据未定）时归域主。 */
    fun creatorOf(todoId: String): String =
        events[todoId]?.creatorDevice?.takeIf { it.isNotEmpty() } ?: ownerDevice

    /** 受保护字段是否等价（忽略 lastSyncAt 这类每台设备各记各的、非受保护数据）。 */
    fun protectedEquivalent(other: SpaceDoc): Boolean {
        // 能力位与 lastSyncAt 都是每台设备各记各的公告，不算受保护字段，不因此抬 revision。
        fun norm(d: SpaceDevice) = d.copy(lastSyncAt = 0L, allDaySync = false)
        return name == other.name &&
            ownerDevice == other.ownerDevice &&
            legacyClaim == other.legacyClaim &&
            leftDevices == other.leftDevices &&
            roleSeqCaps == other.roleSeqCaps &&
            stableOwner == other.stableOwner &&
            stableOwnerRev == other.stableOwnerRev &&
            devices.map(::norm).sortedBy { it.deviceId } == other.devices.map(::norm).sortedBy { it.deviceId }
    }

    /** 把本机的名字/最近同步时间刷进文档，供发布快照使用。 */
    fun touchLocal(localDevice: String, localName: String, now: Long): SpaceDoc {
        if (localDevice.isEmpty()) return this
        val list = devices.toMutableList()
        val idx = list.indexOfFirst { it.deviceId == localDevice }
        if (idx >= 0) {
            val d = list[idx]
            list[idx] = d.copy(
                name = if (localName.isNotBlank()) localName else d.name,
                lastSyncAt = maxOf(d.lastSyncAt, now),
                allDaySync = true
            )
        } else {
            val role = if (localDevice == ownerDevice) SyncRole.OWNER else SyncRole.PENDING
            list.add(SpaceDevice(localDevice, localName, role, viaLegacy = false, lastSyncAt = now, allDaySync = true))
        }
        return copy(devices = list)
    }
}

/** 空间文档的文本编码（随快照加密；不写日志/不写回执）。 */
object SpaceDocCodec {
    private const val HEADER = "BNDOC1"

    fun encode(doc: SpaceDoc): String {
        val sb = StringBuilder()
        sb.append(HEADER).append('\n')
        sb.append("name=").append(enc(doc.name)).append('\n')
        sb.append("owner=").append(doc.ownerDevice).append('\n')
        sb.append("epoch=").append(doc.epoch).append('\n')
        sb.append("claim=").append(if (doc.legacyClaim) "1" else "0").append('\n')
        sb.append("rev=").append(doc.revision).append('\n')
        sb.append("pub=").append(doc.publisher).append('\n')
        for (d in doc.devices.sortedBy { it.deviceId }) {
            sb.append("dev=").append(listOf(
                d.deviceId, d.role.wire, if (d.viaLegacy) "1" else "0", d.lastSyncAt.toString(), enc(d.name),
                d.nameRev.toString(), if (d.allDaySync) "1" else "0"
            ).joinToString("\t")).append('\n')
        }
        for (id in doc.leftDevices.sorted()) sb.append("left=").append(id).append('\n')
        for ((id, cap) in doc.roleSeqCaps.toSortedMap()) sb.append("cap=").append(id).append('\t').append(cap).append('\n')
        sb.append("stable=").append(doc.stableOwner).append('\n')
        sb.append("srev=").append(doc.stableOwnerRev).append('\n')
        for ((id, m) in doc.events.toSortedMap()) {
            val targets = if (m.policy.targets == null) "A" else "S" + m.policy.targets.sorted().joinToString(",")
            sb.append("ev=").append(listOf(
                id, m.creatorDevice, if (m.policy.enabled) "1" else "0",
                if (m.creatorLeft) "1" else "0", m.rev.toString(), m.updatedBy, targets
            ).joinToString("\t")).append('\n')
        }
        return sb.toString()
    }

    /** 坏文档 / 缺头 → null（调用方当作没有随包文档，旧兼容）。未知行忽略，方便以后只加字段。 */
    fun decode(raw: String?): SpaceDoc? {
        val text = raw ?: return null
        val lines = text.split('\n')
        if (lines.firstOrNull() != HEADER) return null
        var name = ""
        var owner = ""
        var epoch = 0
        var claim = false
        var revision = 0L
        var publisher = ""
        val devices = ArrayList<SpaceDevice>()
        val events = LinkedHashMap<String, EventMeta>()
        val left = LinkedHashSet<String>()
        val caps = LinkedHashMap<String, Long>()
        var stableOwner = ""
        var stableOwnerRev = 0L
        try {
            for (i in 1 until lines.size) {
                val line = lines[i]
                if (line.isEmpty()) continue
                val eq = line.indexOf('=')
                if (eq <= 0) continue
                val key = line.substring(0, eq)
                val value = line.substring(eq + 1)
                when (key) {
                    "name" -> name = dec(value)
                    "owner" -> owner = value
                    "epoch" -> epoch = value.toIntOrNull() ?: 0
                    "claim" -> claim = value == "1"
                    "stable" -> stableOwner = if (SyncIds.isHexId(value)) value else ""
                    "srev" -> stableOwnerRev = (value.toLongOrNull() ?: 0L).coerceAtLeast(0L)
                    "rev" -> revision = (value.toLongOrNull() ?: 0L).coerceAtLeast(0L)
                    "pub" -> publisher = if (SyncIds.isHexId(value)) value else ""
                    "left" -> if (SyncIds.isHexId(value)) left.add(value)
                    "cap" -> {
                        val p = value.split('\t')
                        val cap = p.getOrNull(1)?.toLongOrNull()
                        if (p.size >= 2 && SyncIds.isHexId(p[0]) && cap != null && cap >= 0) caps[p[0]] = cap
                    }
                    "dev" -> {
                        val p = value.split('\t')
                        if (p.size >= 5 && SyncIds.isHexId(p[0])) {
                            val nameRevRaw = p.getOrNull(5)?.toLongOrNull()
                            devices.add(
                                SpaceDevice(
                                    deviceId = p[0],
                                    name = dec(p[4]),
                                    role = SyncRole.fromWire(p[1]) ?: SyncRole.PENDING,
                                    viaLegacy = p[2] == "1",
                                    lastSyncAt = p[3].toLongOrNull() ?: 0L,
                                    // 缺列/坏值按文档 revision 兜底，保守保护域主已设的新名不被旧快照盖回。
                                    nameRev = if (nameRevRaw != null && nameRevRaw >= 0L) nameRevRaw else revision,
                                    // 第 7 列 = 全天同步能力；旧文档没有这列 → false（旧版）。
                                    allDaySync = p.getOrNull(6) == "1"
                                )
                            )
                        }
                    }
                    "ev" -> {
                        val p = value.split('\t')
                        if (p.size >= 7 && SyncIds.isHexId(p[0])) {
                            val targets: Set<String>? = when {
                                p[6] == "A" -> null
                                p[6].startsWith("S") -> p[6].substring(1).split(',').filter { it.isNotEmpty() }.toSet()
                                else -> null
                            }
                            events[p[0]] = EventMeta(
                                todoId = p[0],
                                creatorDevice = if (SyncIds.isHexId(p[1])) p[1] else "",
                                policy = EventSyncPolicy(enabled = p[2] == "1", targets = targets),
                                creatorLeft = p[3] == "1",
                                rev = p[4].toLongOrNull() ?: 0L,
                                updatedBy = p[5]
                            )
                        }
                    }
                }
            }
        } catch (e: Exception) {
            return null
        }
        return SpaceDoc(
            name = name,
            ownerDevice = if (SyncIds.isHexId(owner)) owner else "",
            epoch = epoch.coerceAtLeast(0),
            legacyClaim = claim,
            devices = devices,
            events = events,
            leftDevices = left,
            publisher = publisher,
            revision = revision,
            roleSeqCaps = caps,
            stableOwner = stableOwner,
            stableOwnerRev = stableOwnerRev
        )
    }

    private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")

    private fun dec(s: String): String = try {
        URLDecoder.decode(s, "UTF-8")
    } catch (e: Exception) {
        ""
    }
}

/**
 * 空间文档合并（纯函数）。要求：不丢设备、不把待分配偷偷升成有权限、只有域主（或前任域主宣布转让）
 * 能改角色/空间名；设备自己的名字由自己发布；事项设置按 (rev, updatedBy) 取新；创建者一旦确定不再改变。
 */
object SpaceDocMerge {

    /** 老空间迁移起点：本机临时自称域主（legacyClaim=true），域主并列时设备号小的赢。 */
    fun legacySeed(localDevice: String, localName: String, now: Long): SpaceDoc {
        val devices = if (localDevice.isEmpty()) emptyList() else listOf(
            SpaceDevice(localDevice, localName, SyncRole.OWNER, viaLegacy = true, lastSyncAt = now, allDaySync = true)
        )
        return SpaceDoc(
            name = SyncSpaceName.DEFAULT_OLD_SPACE,
            ownerDevice = localDevice,
            epoch = 0,
            legacyClaim = true,
            devices = devices
        )
    }

    /**
     * @param local 本机当前文档
     * @param incoming 对方快照带来的文档（旧快照为 null）
     * @param sender 发布这份快照的设备号
     * @param localDevice 本机设备号
     * @param localName 本机设备名（空 = 不改名）
     * @param now 本机收到的时间（更新对方 lastSyncAt / 本机 lastSyncAt）
     */
    fun merge(
        local: SpaceDoc,
        incoming: SpaceDoc?,
        sender: String,
        localDevice: String,
        localName: String,
        now: Long
    ): SpaceDoc {
        if (incoming == null) return local.touchLocal(localDevice, localName, now).copy(publisher = "")
        val snd = if (SyncIds.isHexId(incoming.publisher)) incoming.publisher else sender
        val prevOwner = local.ownerDevice
        val incOwner = incoming.ownerDevice.takeIf { SyncIds.isHexId(it) } ?: ""
        val bothLegacy = local.legacyClaim && incoming.legacyClaim
        val localViaLegacy = local.device(localDevice)?.viaLegacy == true

        // B1-R9: keep the recorded stable owner hint, but a stable doc with a HIGHER revision may
        // supersede it (transfer after hint / newer docs); never min-merge conflicting sources.
        var stableOwnerSeen = local.stableOwner
        var stableOwnerRevSeen = local.stableOwnerRev
        if (incoming.stableOwner.isNotEmpty() &&
            (stableOwnerSeen.isEmpty() || incoming.stableOwnerRev > stableOwnerRevSeen)) {
            stableOwnerSeen = incoming.stableOwner
            stableOwnerRevSeen = incoming.stableOwnerRev
        }
        if (local.legacyClaim && !incoming.legacyClaim && incOwner.isNotEmpty() &&
            (stableOwnerSeen.isEmpty() || incoming.revision > stableOwnerRevSeen)) {
            stableOwnerSeen = incOwner
            stableOwnerRevSeen = incoming.revision
        }
        val stableOwnerKnown = stableOwnerSeen.isNotEmpty()

        var owner = prevOwner
        // 迁移期临时自称只用于第一次相遇：任何一次合并后都锁定为确定域主，不再长期保留 claim。
        // 本地还是老空间的临时自称，但对方已经是稳定文档（legacyClaim=false）：直接采纳对方的域主。
        // B1-R：只有发送者就是 incoming 文档写明的域主时才采纳它的稳定文档；
        // 新设备（待分配、刚加入）转发的稳定文档不能触发迁移采纳，否则它会用空设备表/空水位
        // 覆盖掉老空间的 viaLegacy 标记与降级水位。
        // B1-R9: if a stable owner was already recorded, only that owner's doc can be adopted
        // (an old-owner doc replay must not roll back a transfer); without a recorded owner keep
        // the original monotonic revision guard.
        val migrationAdopt = local.legacyClaim && !incoming.legacyClaim && incOwner.isNotEmpty() && (
            // 已知稳定域主本人发布：同名确认或转让公告（owner 变了也认）
            (local.stableOwner.isNotEmpty() && snd == local.stableOwner) ||
            // 文档 owner 自己发布，且与已记录域主一致，或比已记录的稳定域主文档更新（R9-2 可更新提示）
            (snd == incOwner && (
                (local.stableOwner.isEmpty() && incoming.revision >= local.revision) ||
                incOwner == local.stableOwner ||
                incoming.revision > local.stableOwnerRev
            ))
        )
        // B1-R7 ownerConfirm: keep legacyClaim until the real owner doc arrives.
        val ownerConfirm = local.legacyClaim && !incoming.legacyClaim && incOwner.isNotEmpty() &&
            incOwner == prevOwner && prevOwner == localDevice
        // B1-R8: once any stable doc named a domain owner, a tie between two legacy claims must NOT
        // pick min-id and clear claim; keep the claim and wait for that owner's own doc.
        var legacyClaim = local.legacyClaim && !migrationAdopt && !ownerConfirm &&
            !(bothLegacy && !stableOwnerKnown)
        var name = local.name
        var epoch = maxOf(local.epoch, incoming.epoch)
        var revision = local.revision

        // 1) 老空间并列主张：只有迁移期（双方 legacyClaim）才允许按设备号最小者重新定域主。
        var legacyTie = false
        if (incOwner.isNotEmpty()) {
            when {
                owner.isEmpty() -> owner = incOwner
                incOwner != owner && bothLegacy -> {
                    if (stableOwnerKnown) {
                        owner = stableOwnerSeen
                    } else {
                        legacyTie = true
                        if (incOwner < owner) owner = incOwner
                    }
                }
                migrationAdopt -> owner = incOwner
            }
        }
        if (owner.isEmpty()) owner = localDevice

        // 2) 受保护字段（空间名/域主/设备角色表/退出名单）：只接受可信来源且 revision 不低于本地的文档。
        //    可信来源 = 本地已知的现任域主，或本地已知的前任域主（它宣布「转让给谁」）。
        val trustedSender = snd.isNotEmpty() && when {
            prevOwner.isEmpty() -> incOwner.isNotEmpty() && snd == incOwner
            snd == owner || snd == prevOwner -> true
            else -> false
        }
        // 老空间双方 revision 都是 0 的并列期：只并集，不整表替换（不能把本机从设备表里丢出去）。
        val legacyUnion = bothLegacy && local.revision == 0L && incoming.revision == 0L
        val acceptProtected = migrationAdopt ||
            (trustedSender && incoming.revision >= local.revision && !legacyUnion)
        if (acceptProtected) {
            owner = incOwner.ifEmpty { owner }
            name = incoming.name.takeIf { SyncSpaceName.valid(it) != null } ?: name
            revision = incoming.revision
        } else if (legacyTie) {
            if (name.isBlank() && incoming.name.isNotBlank()) name = incoming.name
        } else if (name.isBlank() && SyncSpaceName.valid(incoming.name) != null) {
            name = incoming.name
        }
        if (name.isBlank()) name = SyncSpaceName.DEFAULT_OLD_SPACE

        // 3) 设备表
        val map = LinkedHashMap<String, SpaceDevice>()
        var senderNameAccepted = false
        if (acceptProtected) {
            // B7：可信域主的新文档是设备表的权威快照 → 不在文档里的设备（被移出/换锁后残留）移除。
            for (d in incoming.devices) {
                if (!SyncIds.isHexId(d.deviceId)) continue
                map[d.deviceId] = d.copy(
                    lastSyncAt = if (d.deviceId == snd) maxOf(d.lastSyncAt, now) else d.lastSyncAt
                )
            }
        } else {
            for (d in local.devices) map[d.deviceId] = d
            for (d in incoming.devices) {
                if (!SyncIds.isHexId(d.deviceId)) continue
                val mine = map[d.deviceId]
                if (mine == null) {
                    // 非可信来源只能公告新设备：老的按成员、新的先待分配；不能自己指定角色。
                    val role = if (d.viaLegacy) SyncRole.MEMBER else SyncRole.PENDING
                    val senderName = d.deviceId == snd && d.name.isNotEmpty()
                    if (senderName) senderNameAccepted = true
                    map[d.deviceId] = d.copy(
                        role = role,
                        nameRev = if (senderName) maxOf(d.nameRev, incoming.revision) else d.nameRev,
                        lastSyncAt = if (d.deviceId == snd) maxOf(d.lastSyncAt, now) else d.lastSyncAt,
                        // 新设备的能力只认发布者自己的公告；非发布者不替别人声明。
                        allDaySync = if (d.deviceId == snd) d.allDaySync else false
                    )
                } else {
                    var merged = mine
                    if (d.deviceId == snd) {
                        // 发布者只能改自己的名字 / 最近同步时间；角色来自域主文档。
                        // 名字有自己的来源版本 nameRev：域主改别的东西把文档 revision 抬高，不会丢掉
                        // 成员还没被域主收到的自改名；旧快照的 revision 低于名字来源版本时则必须忽略。
                        if (d.name.isNotEmpty() && d.name != mine.name && incoming.revision >= mine.nameRev) {
                            merged = merged.copy(
                                name = d.name,
                                nameRev = maxOf(mine.nameRev, incoming.revision)
                            )
                            senderNameAccepted = true
                        }
                        merged = merged.copy(lastSyncAt = maxOf(mine.lastSyncAt, now))
                        // 能力随发布者自己的新文档更新：旧版本发布的文档没有这一列 → 降回 false（保守）。
                        merged = merged.copy(allDaySync = d.allDaySync)
                    }
                    if (d.viaLegacy) merged = merged.copy(viaLegacy = true)
                    map[d.deviceId] = merged
                }
            }
        }

        // 域主 / 本机必须在设备表里；本机从不因别人的文档被删掉，失配时先待分配（等域主确认角色）。
        if (owner.isNotEmpty()) {
            val cur = map[owner]
            map[owner] = (cur ?: SpaceDevice(owner)).copy(role = SyncRole.OWNER)
        }
        if (localDevice.isNotEmpty()) {
            val cur = map[localDevice]
            if (cur == null) {
                map[localDevice] = SpaceDevice(
                    localDevice, localName,
                    when {
                        localDevice == owner -> SyncRole.OWNER
                        localViaLegacy -> SyncRole.MEMBER
                        else -> SyncRole.PENDING
                    },
                    viaLegacy = localViaLegacy,
                    lastSyncAt = now
                )
            } else {
                // 只有比本机更新的域主文档才能用它的名字（域主改我显示名时 revision+1）。
                // 同 revision 的旧快照 / 我自己刚改的名字不能互相盖掉；nameRev 要跟着被采用的那个名字走。
                val keepOwnerName = acceptProtected && incoming.revision > local.revision && cur.name.isNotBlank()
                val chosenName = when {
                    keepOwnerName -> cur.name
                    localName.isNotBlank() -> localName
                    else -> cur.name
                }
                val chosenNameRev = when {
                    keepOwnerName -> cur.nameRev
                    localName.isNotBlank() -> local.device(localDevice)?.nameRev ?: 0L
                    else -> cur.nameRev
                }
                map[localDevice] = cur.copy(
                    role = if (localDevice == owner) SyncRole.OWNER else cur.role,
                    name = chosenName,
                    nameRev = chosenNameRev,
                    lastSyncAt = maxOf(cur.lastSyncAt, now)
                )
            }
        }
        val devices = map.values.map {
            if (it.deviceId == owner) it.copy(role = SyncRole.OWNER)
            else if (it.role == SyncRole.OWNER) it.copy(role = if (it.viaLegacy) SyncRole.MEMBER else SyncRole.ADMIN)
            else it
        }

        // 4) 已退出设备
        val left = LinkedHashSet<String>()
        if (acceptProtected) {
            left.addAll(incoming.leftDevices)
        } else {
            left.addAll(local.leftDevices)
            left.addAll(incoming.leftDevices)
        }
        left.remove(owner)

        // 4.5) 角色降级水位：权威文档整体接管；并列期按设备取较高水位（历史合法版本只增不减）。
        val caps = LinkedHashMap<String, Long>()
        if (acceptProtected) {
            caps.putAll(incoming.roleSeqCaps)
        } else {
            caps.putAll(local.roleSeqCaps)
            for ((id, c) in incoming.roleSeqCaps) caps[id] = maxOf(caps[id] ?: 0L, c)
            // 老并列迁移时也保留本机已知水位
            for ((id, c) in local.roleSeqCaps) caps[id] = maxOf(caps[id] ?: 0L, c)
        }

        // 5) 事项设置（不属于受保护字段：按角色各自可改，按 (rev, updatedBy) 取新并确定性收敛）
        val events = LinkedHashMap<String, EventMeta>()
        events.putAll(local.events)
        for ((id, inc) in incoming.events) {
            val mine = events[id]
            if (mine == null) {
                events[id] = inc.copy(
                    creatorDevice = if (SyncIds.isHexId(inc.creatorDevice)) inc.creatorDevice else ""
                )
                continue
            }
            val mineUpdated = mine.rev > inc.rev ||
                (mine.rev == inc.rev && (inc.updatedBy.isEmpty() || mine.updatedBy >= inc.updatedBy))
            val base = if (mineUpdated) mine else inc
            val creator = if (mine.creatorDevice.isNotEmpty()) mine.creatorDevice else inc.creatorDevice
            events[id] = base.copy(
                creatorDevice = creator,
                creatorLeft = mine.creatorLeft || inc.creatorLeft,
                rev = maxOf(mine.rev, inc.rev)
            )
        }
        // B3：老空间并列期（双方 legacyClaim）里各写各的老事项创建者，统一改为最终域主（设备号最小者）。
        // 非并列迁移只把空创建者补成最终域主；真正新事项的创建者不动。
        for (id in events.keys.toList()) {
            val m = events.getValue(id)
            // 只归一「迁移起点自动勾选」的老占位（rev=0 且没有 updatedBy）：
            // 老空间并列期里成员新建并勾选的新事项 rev>=1，创建者必须保持该成员，不能被改成域主。
            val legacyPlaceholder = m.rev == 0L && m.updatedBy.isEmpty()
            val fixed = when {
                bothLegacy && legacyPlaceholder -> m.copy(creatorDevice = owner)
                m.creatorDevice.isEmpty() -> m.copy(creatorDevice = owner)
                else -> m
            }
            events[id] = fixed
        }

        var result = SpaceDoc(
            name = name,
            ownerDevice = owner,
            epoch = epoch,
            legacyClaim = legacyClaim,
            devices = devices,
            events = events,
            leftDevices = left,
            publisher = "",
            revision = revision,
            roleSeqCaps = caps,
            stableOwner = if (legacyClaim) stableOwnerSeen else "",
            stableOwnerRev = if (legacyClaim) stableOwnerRevSeen else 0L
        )
        // 域主在合并中吸收了别人的公告（新设备加入、成员改名、退出公告、迁移并列）→ revision+1，
        // 这份更新后的受保护状态才会被其余设备接受；无变化时只保留收到的新 revision。
        if (localDevice.isNotEmpty() && localDevice == result.ownerDevice) {
            val baseRev = maxOf(result.revision, local.revision, if (acceptProtected) incoming.revision else 0L)
            if (result.protectedEquivalent(local)) {
                result = result.copy(revision = baseRev)
            } else {
                val nextRev = baseRev + 1L
                result = result.copy(revision = nextRev)
                if (senderNameAccepted) {
                    // 域主把收到的自改名锚在自己的新 revision 上：之后同一/更旧快照（哪怕已升到中间 revision）
                    // 都不能再把刚收下的名字盖回旧名。
                    result = result.copy(devices = result.devices.map {
                        if (it.deviceId == snd) it.copy(nameRev = nextRev) else it
                    })
                }
            }
        }
        return result
    }
    /** 修改某条事项的同步设置（调用方已校验权限）。返回新文档。 */
    fun withEventPolicy(
        doc: SpaceDoc,
        todoId: String,
        creatorDevice: String,
        policy: EventSyncPolicy,
        actorDevice: String
    ): SpaceDoc {
        val old = doc.events[todoId]
        // 已有元数据（含老数据迁移里 creator 为空占位）→ 创建者不因改名单而变；只有全新事项才用传入的创建者。
        val creator = old?.creatorDevice ?: creatorDevice
        val meta = EventMeta(
            todoId = todoId,
            creatorDevice = creator,
            policy = policy,
            creatorLeft = old?.creatorLeft == true,
            rev = (old?.rev ?: 0L) + 1L,
            updatedBy = actorDevice
        )
        return doc.copy(events = doc.events + (todoId to meta))
    }

    /** 老数据迁移：有版本（或映射）但没元数据的事项 → 自动已勾选、名单全部设备、创建者归域主。 */
    fun legacyAutoCheck(doc: SpaceDoc, todoIds: Collection<String>): SpaceDoc {
        var changed = false
        val events = LinkedHashMap(doc.events)
        val creator = doc.ownerDevice
        for (id in todoIds) {
            if (events.containsKey(id)) continue
            events[id] = EventMeta(
                todoId = id,
                creatorDevice = creator,
                policy = EventSyncPolicy.ALL_DEVICES,
                rev = 0L,
                updatedBy = ""
            )
            changed = true
        }
        return if (changed) doc.copy(events = events) else doc
    }

    /** 域主转让：新域主必须是已分配角色的设备；原域主变管理者。 */
    fun transferOwner(doc: SpaceDoc, actor: String, newOwner: String): SpaceDoc? {
        if (actor != doc.ownerDevice || actor == newOwner) return null
        val target = doc.device(newOwner) ?: return null
        if (target.role == SyncRole.PENDING || newOwner in doc.leftDevices) return null
        val devices = doc.devices.map {
            when (it.deviceId) {
                newOwner -> it.copy(role = SyncRole.OWNER)
                actor -> it.copy(role = SyncAccessRules.roleAfterTransfer(SyncRole.OWNER))
                else -> it
            }
        }
        return doc.copy(
            ownerDevice = newOwner, devices = devices, legacyClaim = false,
            revision = doc.revision + 1L
        )
    }

    /** 域主分配/升降角色（不能直接造第二个域主，转让走 transferOwner）。 */
    fun assignRole(
        doc: SpaceDoc,
        actor: String,
        deviceId: String,
        role: SyncRole,
        maxSeqForDevice: Long = 0L
    ): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        if (deviceId == doc.ownerDevice || role == SyncRole.OWNER) return null
        val target = doc.device(deviceId) ?: return null
        if (target.role == SyncRole.PENDING && role == SyncRole.PENDING) return null
        if (deviceId in doc.leftDevices) return null
        val devices = doc.devices.map { if (it.deviceId == deviceId) it.copy(role = role) else it }
        // 权限调低（管理者→成员/待分配，成员→待分配）时记下该设备此前写到的最大 seq：
        // 水位以内的版本是降级前任内合法历史（所有设备含新设备必须接受），水位以上才按新角色拒绝。
        val caps = LinkedHashMap(doc.roleSeqCaps)
        // 任何权限调低都写水位：管理者→成员/待分配（不能再改别人的），成员→待分配（连自己的也不能改）。
        val downgraded = (target.role == SyncRole.ADMIN && role != SyncRole.ADMIN) ||
            (target.role == SyncRole.MEMBER && role == SyncRole.PENDING)
        if (downgraded) {
            caps[deviceId] = maxOf(caps[deviceId] ?: 0L, maxSeqForDevice)
            return doc.copy(devices = devices, revision = doc.revision + 1L, roleSeqCaps = caps)
        }
        return doc.copy(devices = devices, revision = doc.revision + 1L)
    }

    /**
     * 换锁（移出 / 主动退出确认）：移除设备、把它们创建的事项标为创建者已离场（由域主接管），epoch+1。
     * 返回新文档；调用方负责生成新钥匙/新主题/新配对码。域主自己不能被这里移除。
     */
    fun rotate(
        doc: SpaceDoc,
        actor: String,
        remove: Set<String>,
        maxSeqByDevice: Map<String, Long> = emptyMap()
    ): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val targets = remove.filter { it != doc.ownerDevice && it != actor }.toSet()
        if (targets.isEmpty()) return null
        val devices = doc.devices.filter { it.deviceId !in targets }
        val events = doc.events.mapValues { (_, m) ->
            if (m.creatorDevice in targets) m.copy(creatorLeft = true) else m
        }
        val left = doc.leftDevices - targets
        val caps = LinkedHashMap(doc.roleSeqCaps)
        // 移出=权限归零：记下移除时已见该设备最大 seq，水位以内的历史版本（含删除墓碑）所有设备都接受。
        for (t in targets) caps[t] = maxOf(caps[t] ?: 0L, maxSeqByDevice[t] ?: 0L)
        return doc.copy(
            devices = devices,
            events = events,
            leftDevices = left,
            epoch = doc.epoch + 1,
            legacyClaim = false,
            revision = doc.revision + 1L,
            roleSeqCaps = caps
        )
    }

    /** 域主主动换锁（不针对某台设备，比如有设备退出后重新配对）。返回新文档。 */
    fun rotateAll(
        doc: SpaceDoc,
        actor: String,
        extraRemoved: Set<String> = emptySet(),
        maxSeqByDevice: Map<String, Long> = emptyMap()
    ): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val targets = extraRemoved.filter { it != doc.ownerDevice && it != actor }.toSet()
        val devices = doc.devices.filter { it.deviceId !in targets }
        val events = doc.events.mapValues { (_, m) ->
            if (m.creatorDevice in targets) m.copy(creatorLeft = true) else m
        }
        val caps = LinkedHashMap(doc.roleSeqCaps)
        for (t in targets) caps[t] = maxOf(caps[t] ?: 0L, maxSeqByDevice[t] ?: 0L)
        return doc.copy(
            devices = devices,
            events = events,
            leftDevices = doc.leftDevices - targets,
            epoch = doc.epoch + 1,
            legacyClaim = false,
            revision = doc.revision + 1L,
            roleSeqCaps = caps
        )
    }

    fun rename(doc: SpaceDoc, actor: String, rawName: String): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val valid = SyncSpaceName.valid(rawName) ?: return null
        return doc.copy(name = valid, revision = doc.revision + 1L)
    }

    fun renameDevice(doc: SpaceDoc, actor: String, rawName: String): SpaceDoc? {
        val valid = SyncDeviceName.valid(rawName) ?: return null
        val bump = if (actor == doc.ownerDevice) doc.revision + 1L else doc.revision
        val devices = doc.devices.map {
            if (it.deviceId == actor) it.copy(name = valid, nameRev = maxOf(it.nameRev, bump)) else it
        }
        // 域主改本机名属于受保护字段（域主设备名），bump revision；普通成员只发布自己的公告，不 bump。
        return doc.copy(devices = devices, revision = bump)
    }

    /**
     * 域主改任意设备（含成员）的显示名——不是改设备号。
     * 属于受保护字段，revision +1；收到域主文档的设备会把自己在文档里的名字同步写回本机设置。
     */
    fun renameDeviceByOwner(doc: SpaceDoc, actor: String, targetDeviceId: String, rawName: String): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        if (targetDeviceId != actor && doc.devices.none { it.deviceId == targetDeviceId }) return null
        val valid = SyncDeviceName.valid(rawName) ?: return null
        val nextRev = doc.revision + 1L
        val devices = doc.devices.map {
            if (it.deviceId == targetDeviceId) it.copy(name = valid, nameRev = nextRev) else it
        }
        return doc.copy(devices = devices, revision = nextRev)
    }
}

/**
 * 一次「收到快照」的纯计划：合并空间文档 + 老数据自动已勾选 + 按新文档过滤出本机可见的版本。
 * 不碰数据库；引擎拿到结果后再交给 ImportPlanner（它继续做首次认领/冲突数学）。
 */
object SyncDocMergeEngine {
    data class Result(
        val doc: SpaceDoc,
        val localVersions: List<SyncVersion>,
        val incomingVersions: List<SyncVersion>,
        /** 被最新角色表拒绝的越权版本数（界面显示，不含正文）。 */
        val rejectedUnauthorized: Int = 0
    )

    /**
     * 版本作者的改动是否仍被最新角色表允许（B1）：
     * - 创建者自己的版本永远有效（含被移出/离场的创建者：它留在空间的事项由域主接管，内容版本不能丢）；
     * - 现任域主 / 管理者可以改任何事项；
     * - 成员 / 待分配 / 已不在名单里的设备改别人的事项 → 拒绝（被降级设备离线期间的越权修改在这里被拒）。
     */
    fun authorAllowed(doc: SpaceDoc, version: SyncVersion): Boolean {
        // B1-R：降级前任内写下的合法历史（含删除墓碑）一律按水位放行，新设备/滞后设备也一致收敛；
        // 只有 seq 超过水位的、降级后新写的越权版本才按当前角色拒绝。
        val cap = doc.roleSeqCaps[version.deviceId]
        if (cap != null && version.seq <= cap) return true
        val role = doc.roleOf(version.deviceId)
        if (role == SyncRole.PENDING) return false
        val meta = doc.events[version.todoId]
        val creator = doc.creatorOf(version.todoId)
        val creatorLeft = meta?.creatorLeft == true
        return SyncAccessRules.canEditEvent(role, version.deviceId, creator, creatorLeft)
    }

    private fun forEachMax(a: Collection<SyncVersion>, b: Collection<SyncVersion>, device: String): Long =
        maxOf(
            a.filter { it.deviceId == device }.maxOfOrNull { it.seq } ?: 0L,
            b.filter { it.deviceId == device }.maxOfOrNull { it.seq } ?: 0L
        )

    fun prepare(
        localDoc: SpaceDoc,
        localVersions: Collection<SyncVersion>,
        incomingVersions: Collection<SyncVersion>,
        incomingDoc: SpaceDoc?,
        sender: String,
        localDevice: String,
        localName: String,
        now: Long
    ): Result {
        val merged = SpaceDocMerge.merge(localDoc, incomingDoc, sender, localDevice, localName, now)
        val ids = LinkedHashSet<String>()
        for (v in localVersions) ids.add(v.todoId)
        for (v in incomingVersions) ids.add(v.todoId)
        // 有版本但没元数据 = 旧数据：自动已勾选、名单全部设备、创建者归域主。
        var doc = SpaceDocMerge.legacyAutoCheck(merged, ids)
        // B1-R 旧空间迁移：旧版 App 没有角色门槛，任何老设备在升级前改/删别人的事项都是合法历史。
        // 迁移窗口内（还有 viaLegacy 老设备 / 本地仍是 legacyClaim / 尚无域主），把所有出现在版本里的
        // 未知作者也登记为 viaLegacy 成员，并把已知最大 seq 记成水位（只写一次，之后不抬高）：
        //  · 老成员一直不升级、只发 v1/v2 无文档旧快照 → 也能按水位接受它的历史编辑与删除墓碑；
        //  · 域主本机早先收到、但设备表里还没有这个作者的旧版本 → 新设备收到时同样不拒。
        // 已有水位的作者（降级/移出/离任时写的）不重复登记、不改角色：被移出的设备不会被重新拉回。
        val legacyWindow = localDoc.legacyClaim || localDoc.ownerDevice.isEmpty() ||
            doc.devices.any { it.viaLegacy }
        if (legacyWindow) {
            val caps = HashMap(doc.roleSeqCaps)
            val devices = doc.devices.toMutableList()
            val authors = LinkedHashSet<String>()
            for (v in localVersions) if (SyncIds.isHexId(v.deviceId)) authors.add(v.deviceId)
            for (v in incomingVersions) if (SyncIds.isHexId(v.deviceId)) authors.add(v.deviceId)
            for (a in authors) {
                val d = doc.device(a)
                if (d == null) {
                    if (caps[a] == null) {
                        devices.add(SpaceDevice(a, "", SyncRole.MEMBER, viaLegacy = true, lastSyncAt = now))
                        caps[a] = forEachMax(localVersions, incomingVersions, a)
                    }
                } else if (d.viaLegacy && caps[a] == null) {
                    caps[a] = forEachMax(localVersions, incomingVersions, a)
                }
            }
            if (devices.size != doc.devices.size || caps != doc.roleSeqCaps) {
                doc = doc.copy(devices = devices, roleSeqCaps = caps)
            }
        }
        // 旧版 App（v1/v2 快照、没有空间文档）在老空间迁移期不按作者过滤：那时没有角色概念。
        val legacyIncoming = incomingDoc == null && (localDoc.legacyClaim || localDoc.ownerDevice.isEmpty())
        var rejected = 0
        // B1-R：本机版本表里已经落库的版本是既成事实 —— 不能因为作者后来被降级就把合法历史版本擦掉
        // （尤其删除墓碑被擦会导致事项复活）。只拒绝「降级之后新写、本地从未见过」的越权版本。
        val knownKeys = localVersions.mapTo(HashSet()) { it.key }
        val localAllowed = localVersions.toList()
        val incomingAllowed = incomingVersions.filter { v ->
            val ok = legacyIncoming || v.key in knownKeys || authorAllowed(doc, v)
            if (!ok) rejected++
            ok
        }
        val local = SyncVisibility.filterLocalVersions(doc, localAllowed, localDevice)
        val incoming = SyncVisibility.filterLocalVersions(doc, incomingAllowed, localDevice)
        return Result(doc, local, incoming, rejected)
    }
}

/** 待分配设备的「可见范围」净化：设备列表 / 退出设备 / 空间名一律不暴露（B6）。 */
object SyncStatusPrivacy {
    fun devices(doc: SpaceDoc?, deviceId: String): List<SpaceDevice> =
        if (doc == null || doc.roleOf(deviceId) == SyncRole.PENDING) emptyList() else doc.devices

    fun leftDevices(doc: SpaceDoc?, deviceId: String): Set<String> =
        if (doc == null || doc.roleOf(deviceId) == SyncRole.PENDING) emptySet() else doc.leftDevices

    fun spaceName(doc: SpaceDoc?, deviceId: String): String =
        if (doc == null || doc.roleOf(deviceId) == SyncRole.PENDING) "" else doc.name
}

/**
 * 按空间文档决定「哪些版本该发给别人 / 哪些该落成本机副本」。
 * - 未勾选（enabled=false）：永不进发出快照；创建者本机保留原件，其他设备删副本。
 * - 待分配：什么都看不到。
 * - 指定名单：名单里的设备才收；创建者始终在名单里。
 */
object SyncVisibility {

    /** 这条事项在本地是否应呈现（= creator，或已勾选且本机在收件名单里；待分配永远 false）。 */
    fun localVisible(doc: SpaceDoc?, todoId: String, localDevice: String): Boolean {
        if (doc == null) return true // 没有空间文档的旧逻辑：保持旧行为（迁移由调用方先做）
        if (doc.roleOf(localDevice) == SyncRole.PENDING) return false
        val meta = doc.events[todoId] ?: return true // 老事项还没迁移元数据时不偷偷删
        val creator = doc.creatorOf(todoId)
        if (creator == localDevice) return true
        if (!meta.policy.enabled) return false
        return SyncAccessRules.recipients(meta.policy, doc.assignedDevices(), creator).contains(localDevice)
    }

    /** 是否应把这条的版本放进发出的快照：待分配不发；未勾选不发；已勾选且（创建者或收件人）。 */
    fun outgoingVisible(doc: SpaceDoc?, todoId: String, localDevice: String): Boolean {
        if (doc == null) return true
        if (doc.roleOf(localDevice) == SyncRole.PENDING) return false
        val meta = doc.events[todoId] ?: return true
        if (!meta.policy.enabled) return false
        return localVisible(doc, todoId, localDevice)
    }

    /** 只保留本机可见的版本（接收后/本地落账前的统一过滤）。 */
    fun filterLocalVersions(doc: SpaceDoc?, versions: List<SyncVersion>, localDevice: String): List<SyncVersion> =
        if (doc == null) versions else versions.filter { localVisible(doc, it.todoId, localDevice) }

    /** 只保留该发出的版本（导出 / 联网发布）。 */
    fun filterOutgoingVersions(doc: SpaceDoc?, versions: List<SyncVersion>, localDevice: String): List<SyncVersion> =
        if (doc == null) versions else versions.filter { outgoingVisible(doc, it.todoId, localDevice) }

    /** 某条事项当前对 actor 来说能不能改（内容 / 勾选 / 名单）。 */
    fun canEditEvent(doc: SpaceDoc?, todoId: String, actorDevice: String): Boolean {
        if (doc == null) return true
        val role = doc.roleOf(actorDevice)
        if (role == SyncRole.PENDING) return false
        val meta = doc.events[todoId] ?: return true // 从未同步的本机事项：谁的本机谁可改
        return SyncAccessRules.canEditEvent(role, actorDevice, doc.creatorOf(todoId), meta.creatorLeft)
    }

    /** actor 能不能把这条从空间彻底删除（创建者自己，或创建者离场后域主/管理者）。 */
    fun canDeleteEverywhere(doc: SpaceDoc?, todoId: String, actorDevice: String): Boolean {
        if (doc == null) return true
        val role = doc.roleOf(actorDevice)
        if (role == SyncRole.PENDING) return false
        val meta = doc.events[todoId] ?: return true
        return SyncAccessRules.canDeleteEventEverywhere(role, actorDevice, doc.creatorOf(todoId), meta.creatorLeft)
    }
}

/**
 * 旧版互操作（≤3.22.3 收到 kind=bellnote 且 allDay=true 会判 bad-kind、整份拒收）：
 * 只有空间里全部参与设备都自报支持时才发送带 allDay 的 bellnote 版本；只要还有旧版，
 * 本机仍保留全天数据，但暂缓发布这些版本（旧版既不被拒收，也不会把全天改写成定时）。
 * 老设备升级后各发一次空间文档带上能力列，自动恢复发送。
 */
object SyncBellnoteAllDay {
    fun allowed(doc: SpaceDoc?): Boolean = doc == null || doc.allDevicesSupportBellnoteAllDay()

    fun filterOutgoingVersions(doc: SpaceDoc?, versions: List<SyncVersion>, localDevice: String): List<SyncVersion> {
        val visible = SyncVisibility.filterOutgoingVersions(doc, versions, localDevice)
        if (allowed(doc)) return visible
        return visible.filter { !(it.content.kind == TodoContent.KIND_BELLNOTE && it.content.allDay) }
    }
}

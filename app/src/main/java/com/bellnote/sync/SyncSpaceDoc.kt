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
    val lastSyncAt: Long = 0L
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
    val publisher: String = ""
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

    /** 把本机的名字/最近同步时间刷进文档，供发布快照使用。 */
    fun touchLocal(localDevice: String, localName: String, now: Long): SpaceDoc {
        if (localDevice.isEmpty()) return this
        val list = devices.toMutableList()
        val idx = list.indexOfFirst { it.deviceId == localDevice }
        if (idx >= 0) {
            val d = list[idx]
            list[idx] = d.copy(
                name = if (localName.isNotBlank()) localName else d.name,
                lastSyncAt = maxOf(d.lastSyncAt, now)
            )
        } else {
            val role = if (localDevice == ownerDevice) SyncRole.OWNER else SyncRole.PENDING
            list.add(SpaceDevice(localDevice, localName, role, viaLegacy = false, lastSyncAt = now))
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
        sb.append("pub=").append(doc.publisher).append('\n')
        for (d in doc.devices.sortedBy { it.deviceId }) {
            sb.append("dev=").append(listOf(
                d.deviceId, d.role.wire, if (d.viaLegacy) "1" else "0", d.lastSyncAt.toString(), enc(d.name)
            ).joinToString("\t")).append('\n')
        }
        for (id in doc.leftDevices.sorted()) sb.append("left=").append(id).append('\n')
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
        var publisher = ""
        val devices = ArrayList<SpaceDevice>()
        val events = LinkedHashMap<String, EventMeta>()
        val left = LinkedHashSet<String>()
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
                    "pub" -> publisher = if (SyncIds.isHexId(value)) value else ""
                    "left" -> if (SyncIds.isHexId(value)) left.add(value)
                    "dev" -> {
                        val p = value.split('\t')
                        if (p.size >= 5 && SyncIds.isHexId(p[0])) {
                            devices.add(
                                SpaceDevice(
                                    deviceId = p[0],
                                    name = dec(p[4]),
                                    role = SyncRole.fromWire(p[1]) ?: SyncRole.PENDING,
                                    viaLegacy = p[2] == "1",
                                    lastSyncAt = p[3].toLongOrNull() ?: 0L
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
            publisher = publisher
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
            SpaceDevice(localDevice, localName, SyncRole.OWNER, viaLegacy = true, lastSyncAt = now)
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
        // 发布者：随包文档自报的设备号（可信度仅用于「它是不是现任/前任域主」）
        val snd = if (incoming.publisher.isNotEmpty() && SyncIds.isHexId(incoming.publisher)) incoming.publisher else sender
        var owner = local.ownerDevice
        var legacyClaim = local.legacyClaim
        var name = local.name
        var epoch = maxOf(local.epoch, incoming.epoch)

        // 1) 域主：本地没有 → 采纳来件；老空间并列主张 → 设备号小的赢；现任域主宣布转让 → 采纳。
        val incOwner = incoming.ownerDevice
        if (incOwner.isNotEmpty() && SyncIds.isHexId(incOwner)) {
            when {
                owner.isEmpty() -> {
                    owner = incOwner
                    legacyClaim = incoming.legacyClaim
                }
                incOwner != owner -> {
                    if (legacyClaim && incoming.legacyClaim) {
                        if (incOwner < owner) {
                            owner = incOwner
                            legacyClaim = true
                        }
                    } else if (snd == local.ownerDevice || local.ownerDevice.isEmpty()) {
                        owner = incOwner
                        legacyClaim = incoming.legacyClaim
                    }
                }
                else -> {
                    // 同一域主：收到现任域主带 epoch 的正式文档后，迁移期主张可以落定
                    if (legacyClaim && !incoming.legacyClaim && snd == owner) legacyClaim = false
                }
            }
        }
        if (owner.isEmpty()) owner = localDevice

        // 2) 空间名：只有域主（或刚被宣布为域主的人）能改。
        if (incoming.name.isNotBlank() && SyncSpaceName.valid(incoming.name) != null) {
            if (name.isBlank()) name = incoming.name
            else if (incoming.name != name && (snd == owner || snd == local.ownerDevice || local.ownerDevice.isEmpty())) {
                name = incoming.name
            }
        }
        if (name.isBlank()) name = SyncSpaceName.DEFAULT_OLD_SPACE

        // 信任判定：现任域主，或本地记录的前任域主（转让宣布者）。
        val senderTrusted = snd.isNotEmpty() && (snd == owner || snd == local.ownerDevice || local.ownerDevice.isEmpty())

        // 3) 设备
        val map = LinkedHashMap<String, SpaceDevice>()
        for (d in local.devices) map[d.deviceId] = d
        for (d in incoming.devices) {
            if (!SyncIds.isHexId(d.deviceId)) continue
            val mine = map[d.deviceId]
            if (mine == null) {
                val role = when {
                    d.deviceId == owner -> SyncRole.OWNER
                    senderTrusted && d.role != SyncRole.OWNER -> d.role
                    d.viaLegacy && !senderTrusted -> SyncRole.MEMBER
                    d.role == SyncRole.MEMBER && d.viaLegacy -> SyncRole.MEMBER
                    else -> SyncRole.PENDING
                }
                map[d.deviceId] = d.copy(
                    role = role,
                    lastSyncAt = if (d.deviceId == snd) maxOf(d.lastSyncAt, now) else d.lastSyncAt
                )
            } else {
                var merged = mine
                if (senderTrusted) {
                    merged = merged.copy(role = d.role, viaLegacy = mine.viaLegacy || d.viaLegacy)
                    if (d.name.isNotEmpty()) merged = merged.copy(name = d.name)
                    merged = merged.copy(lastSyncAt = maxOf(mine.lastSyncAt, d.lastSyncAt))
                } else {
                    if (d.deviceId == snd && d.name.isNotEmpty()) merged = merged.copy(name = d.name)
                    if (d.viaLegacy) merged = merged.copy(viaLegacy = true)
                    merged = merged.copy(lastSyncAt = maxOf(mine.lastSyncAt, d.lastSyncAt))
                }
                if (d.deviceId == snd) merged = merged.copy(lastSyncAt = maxOf(merged.lastSyncAt, now))
                map[d.deviceId] = merged
            }
        }
        // 域主 / 本机必须在名单里
        if (owner.isNotEmpty()) {
            val cur = map[owner]
            map[owner] = (cur ?: SpaceDevice(owner)).copy(role = SyncRole.OWNER)
        }
        if (localDevice.isNotEmpty()) {
            val cur = map[localDevice]
            if (cur == null) {
                map[localDevice] = SpaceDevice(
                    localDevice, localName, if (localDevice == owner) SyncRole.OWNER else SyncRole.PENDING,
                    lastSyncAt = now
                )
            } else {
                map[localDevice] = cur.copy(
                    role = if (localDevice == owner) SyncRole.OWNER else cur.role,
                    name = if (localName.isNotBlank()) localName else cur.name,
                    lastSyncAt = maxOf(cur.lastSyncAt, now)
                )
            }
        }
        // 角色唯一域主：非 owner 的 OWNER 一律降成管理者
        val devices = map.values.map {
            if (it.deviceId == owner) it.copy(role = SyncRole.OWNER)
            else if (it.role == SyncRole.OWNER) it.copy(role = if (it.viaLegacy) SyncRole.MEMBER else SyncRole.ADMIN)
            else it
        }

        // 4) 已退出的设备
        val left = LinkedHashSet<String>()
        left.addAll(local.leftDevices)
        left.addAll(incoming.leftDevices)
        left.remove(owner) // 域主不能靠公告退出

        // 5) 事项设置
        val events = LinkedHashMap<String, EventMeta>()
        events.putAll(local.events)
        for (id in incoming.events.keys) {
            val inc = incoming.events.getValue(id)
            val mine = events[id]
            if (mine == null) {
                events[id] = inc.copy(creatorDevice = if (SyncIds.isHexId(inc.creatorDevice)) inc.creatorDevice else owner)
                continue
            }
            val mineUpdated = mine.rev > inc.rev ||
                (mine.rev == inc.rev && (inc.updatedBy.isEmpty() || mine.updatedBy >= inc.updatedBy))
            val base = if (mineUpdated) mine else inc
            val creator = when {
                mine.creatorDevice.isNotEmpty() -> mine.creatorDevice
                else -> inc.creatorDevice
            }
            events[id] = base.copy(
                creatorDevice = creator.ifEmpty { owner },
                creatorLeft = mine.creatorLeft || inc.creatorLeft,
                rev = maxOf(mine.rev, inc.rev)
            )
        }
        return SpaceDoc(
            name = name,
            ownerDevice = owner,
            epoch = epoch,
            legacyClaim = legacyClaim,
            devices = devices,
            events = events,
            leftDevices = left,
            publisher = ""
        )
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
        val creator = old?.creatorDevice?.takeIf { it.isNotEmpty() } ?: creatorDevice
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
        return doc.copy(ownerDevice = newOwner, devices = devices, legacyClaim = false)
    }

    /** 域主分配/升降角色（不能直接造第二个域主，转让走 transferOwner）。 */
    fun assignRole(doc: SpaceDoc, actor: String, deviceId: String, role: SyncRole): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        if (deviceId == doc.ownerDevice || role == SyncRole.OWNER) return null
        val target = doc.device(deviceId) ?: return null
        if (target.role == SyncRole.PENDING && role == SyncRole.PENDING) return null
        if (deviceId in doc.leftDevices) return null
        val devices = doc.devices.map { if (it.deviceId == deviceId) it.copy(role = role) else it }
        return doc.copy(devices = devices)
    }

    /**
     * 换锁（移出 / 主动退出确认）：移除设备、把它们创建的事项标为创建者已离场（由域主接管），epoch+1。
     * 返回新文档；调用方负责生成新钥匙/新主题/新配对码。域主自己不能被这里移除。
     */
    fun rotate(doc: SpaceDoc, actor: String, remove: Set<String>): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val targets = remove.filter { it != doc.ownerDevice && it != actor }.toSet()
        if (targets.isEmpty()) return null
        val devices = doc.devices.filter { it.deviceId !in targets }
        val events = doc.events.mapValues { (_, m) ->
            if (m.creatorDevice in targets) m.copy(creatorLeft = true) else m
        }
        val left = doc.leftDevices - targets
        return doc.copy(
            devices = devices,
            events = events,
            leftDevices = left,
            epoch = doc.epoch + 1,
            legacyClaim = false
        )
    }

    /** 域主主动换锁（不针对某台设备，比如有设备退出后重新配对）。返回新文档。 */
    fun rotateAll(doc: SpaceDoc, actor: String, extraRemoved: Set<String> = emptySet()): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val targets = extraRemoved.filter { it != doc.ownerDevice && it != actor }.toSet()
        val devices = doc.devices.filter { it.deviceId !in targets }
        val events = doc.events.mapValues { (_, m) ->
            if (m.creatorDevice in targets) m.copy(creatorLeft = true) else m
        }
        return doc.copy(
            devices = devices,
            events = events,
            leftDevices = doc.leftDevices - targets,
            epoch = doc.epoch + 1,
            legacyClaim = false
        )
    }

    fun rename(doc: SpaceDoc, actor: String, rawName: String): SpaceDoc? {
        if (actor != doc.ownerDevice) return null
        val valid = SyncSpaceName.valid(rawName) ?: return null
        return doc.copy(name = valid)
    }

    fun renameDevice(doc: SpaceDoc, actor: String, rawName: String): SpaceDoc? {
        val valid = SyncDeviceName.valid(rawName) ?: return null
        val devices = doc.devices.map { if (it.deviceId == actor) it.copy(name = valid) else it }
        return doc.copy(devices = devices)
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
        val incomingVersions: List<SyncVersion>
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
        val doc = SpaceDocMerge.legacyAutoCheck(merged, ids)
        val local = SyncVisibility.filterLocalVersions(doc, localVersions.toList(), localDevice)
        val incoming = SyncVisibility.filterLocalVersions(doc, incomingVersions.toList(), localDevice)
        return Result(doc, local, incoming)
    }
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
        val creator = meta.creatorDevice.ifEmpty { doc.ownerDevice }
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
        val creator = meta.creatorDevice.takeIf { it.isNotEmpty() } ?: doc.ownerDevice
        return SyncAccessRules.canEditEvent(role, actorDevice, creator, meta.creatorLeft)
    }

    /** actor 能不能把这条从空间彻底删除（创建者自己，或创建者离场后域主/管理者）。 */
    fun canDeleteEverywhere(doc: SpaceDoc?, todoId: String, actorDevice: String): Boolean {
        if (doc == null) return true
        val role = doc.roleOf(actorDevice)
        if (role == SyncRole.PENDING) return false
        val meta = doc.events[todoId] ?: return true
        val creator = meta.creatorDevice.takeIf { it.isNotEmpty() } ?: doc.ownerDevice
        return SyncAccessRules.canDeleteEventEverywhere(role, actorDevice, creator, meta.creatorLeft)
    }
}

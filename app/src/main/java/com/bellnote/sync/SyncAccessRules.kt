package com.bellnote.sync

/**
 * 同步空间里的角色与权限「纯规则层」。
 * 不碰数据库/网络/界面，安卓与鸿蒙按同一张口径表实现。
 * 安全边界：这些规则在正常安装的 App 内执行，不防故意改客户端作弊。
 */
enum class SyncRole(val wire: String, val label: String) {
    OWNER("owner", "域主"),
    ADMIN("admin", "管理者"),
    MEMBER("member", "成员"),
    PENDING("pending", "待分配");

    companion object {
        fun fromWire(raw: String?): SyncRole? = entries.firstOrNull { it.wire == raw }
    }
}

/**
 * 一条事项的同步设置。
 * enabled=false → 仅本机（不进入任何同步包）。
 * targets=null → 全部设备；非 null → 指定的已分配角色设备。
 * 创建者自己的设备永远在收件名单里（由 [SyncAccessRules.recipients] 保证）。
 */
data class EventSyncPolicy(
    val enabled: Boolean = false,
    val targets: Set<String>? = null
) {
    companion object {
        val LOCAL_ONLY = EventSyncPolicy(enabled = false, targets = null)
        val ALL_DEVICES = EventSyncPolicy(enabled = true, targets = null)
    }
}

object SyncAccessRules {

    /** 待分配的设备什么都看不到，只显示「已加入，等域主分配角色」。 */
    fun canViewSpaceContent(role: SyncRole): Boolean = role != SyncRole.PENDING

    /** 只有域主/管理者/成员能新建事项；待分配不能。 */
    fun canCreateEvent(role: SyncRole): Boolean = role != SyncRole.PENDING

    /** 能否修改这条事项的内容 / 勾选状态（成员只能改自己创建的；创建者离场后不能）。 */
    fun canEditEvent(role: SyncRole, actorDevice: String, creatorDevice: String, creatorLeft: Boolean = false): Boolean = when (role) {
        SyncRole.OWNER, SyncRole.ADMIN -> true
        SyncRole.MEMBER -> !creatorLeft && actorDevice == creatorDevice
        SyncRole.PENDING -> false
    }

    /**
     * 能否彻底删除这条事项（从空间内所有在场设备删掉）。
     * 正常只有创建者自己的设备可以；创建者离场后由域主接管 —— 域主/管理者可以从空间彻底删除。
     * 离场设备本机那份无论如何不远程删除。
     */
    fun canDeleteEventEverywhere(
        role: SyncRole,
        actorDevice: String,
        creatorDevice: String,
        creatorLeft: Boolean = false
    ): Boolean = when {
        role == SyncRole.PENDING -> false
        creatorLeft -> role == SyncRole.OWNER || role == SyncRole.ADMIN
        else -> actorDevice == creatorDevice
    }

    /** 冲突只由域主 / 管理者处理；成员不能选。 */
    fun canResolveConflict(role: SyncRole): Boolean =
        role == SyncRole.OWNER || role == SyncRole.ADMIN

    /** 管理设备（移出 / 升降 / 分配 / 转让）只有域主。 */
    fun canManageDevices(role: SyncRole): Boolean = role == SyncRole.OWNER

    /** 已分配到角色的任何设备都能生成配对码；待分配不能。 */
    fun canInvite(role: SyncRole): Boolean = role != SyncRole.PENDING

    /** 只有域主能改空间名 / 空间本身。 */
    fun canRenameSpace(role: SyncRole): Boolean = role == SyncRole.OWNER
    fun canChangeSpaceSettings(role: SyncRole): Boolean = role == SyncRole.OWNER

    /**
     * 域主必须先转让域主才能自己退出（转让后身份已是管理者）；
     * 空间只剩域主一台时也不能退出（可以停用）。所以域主身份本身永远不能直接退出。
     */
    @Suppress("UNUSED_PARAMETER")
    fun canExit(role: SyncRole, ownerIsLastDevice: Boolean = false): Boolean =
        role != SyncRole.OWNER

    /**
     * 合并结果是「删除墓碑」（无冲突）时，本机账本里的 active 行要不要跟着删。
     * - 同步收到的副本（source=sync）总是删；
     * - 本机自己写的墓碑（mineAuthored）：删——本机亲手删的必须生效；
     * - 不是创建者的设备：删——创建者删了，别的设备上的副本 / 自己那条同源记录也要删掉；
     * - 创建者设备 + 墓碑不是自己写的（别人代删）：留着原件（只有创建者自己能彻底删）。
     */
    fun shouldApplyRemoteTombstone(
        activeIsSyncCopy: Boolean,
        localDevice: String,
        creatorDevice: String,
        mineAuthored: Boolean
    ): Boolean {
        if (activeIsSyncCopy) return true
        if (mineAuthored) return true
        if (creatorDevice.isEmpty()) return false
        return localDevice != creatorDevice
    }

    /** 域主转让后，原域主变管理者。 */
    fun roleAfterTransfer(role: SyncRole): SyncRole = if (role == SyncRole.OWNER) SyncRole.ADMIN else role

    /**
     * 这条事项实际发给哪些设备。
     * 未勾选 → 空；已勾选且 targets=null → 全部已分配角色的设备；creator 始终补进名单。
     * 待分配设备不在「全部设备」里（它们分配角色后才开始收历史事项）。
     */
    fun recipients(
        policy: EventSyncPolicy,
        allAssignedDevices: Set<String>,
        creatorDevice: String
    ): Set<String> {
        if (!policy.enabled) return emptySet()
        val base = policy.targets ?: allAssignedDevices
        val out = LinkedHashSet(base)
        if (creatorDevice.isNotEmpty()) out.add(creatorDevice)
        return out
    }

    /**
     * 改名单后：返回要从副本删除的设备（原先在名单、现在不在）；创建者永不删。
     * 新加进名单的设备由调用方补发。
     */
    fun removedRecipients(
        before: EventSyncPolicy,
        after: EventSyncPolicy,
        allAssignedDevices: Set<String>,
        creatorDevice: String
    ): Set<String> {
        val was = recipients(before, allAssignedDevices, creatorDevice)
        val now = recipients(after, allAssignedDevices, creatorDevice)
        // 创建者本机那份永远不删（它永远在名单里；取消勾选也只是本地不分享）
        return (was - now) - creatorDevice
    }

    /**
     * 对端已经在冲突里明确选了「活版本」，生成的新版本严格覆盖了本机自己的墓碑。
     * 只有这种情形才能解除本机 deleted_forever / 让缺失的本机日历原件按活版本重建；
     * 未解决冲突、普通旧活版本回声、对端选删除，都不算。
     */
    fun resolvedLiveReplacesLocalTombstone(
        outcome: TodoOutcome,
        localDevice: String,
        versions: Collection<SyncVersion>
    ): Boolean {
        if (outcome.conflict || outcome.content?.present != true) return false
        val localTombstones = versions.filter {
            it.todoId == outcome.todoId && it.deviceId == localDevice && !it.content.present
        }
        if (localTombstones.isEmpty()) return false
        return outcome.heads.any { head -> localTombstones.any { tomb -> VersionMath.supersedes(head, tomb) } }
    }
}

/** 空间名规则：1～20 字，仅域主可改；可重名，重名列表自动加短编号。 */
object SyncSpaceName {
    const val MAX_LENGTH = 20
    const val DEFAULT_OLD_SPACE = "我的空间"
    const val UNNAMED_LEGACY_JOIN = "未命名空间"

    /** 去掉首尾空白后校验；空、超过 20 字或含控制字符返回 null。 */
    fun valid(raw: String): String? {
        val name = raw.trim()
        if (name.isEmpty() || name.length > MAX_LENGTH) return null
        if (name.any { it.isISOControl() }) return null
        return name
    }

    /** 列表里重名的名称加「（2）」「（3）」短编号；不重名的原样返回。 */
    fun labels(names: List<String>): List<String> {
        val counts = names.groupingBy { it }.eachCount()
        val seen = HashMap<String, Int>()
        return names.map { name ->
            if ((counts[name] ?: 0) > 1) {
                val n = (seen[name] ?: 0) + 1
                seen[name] = n
                "$name（$n）"
            } else {
                name
            }
        }
    }
}

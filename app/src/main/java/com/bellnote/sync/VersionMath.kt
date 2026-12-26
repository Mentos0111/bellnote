package com.bellnote.sync

/**
 * 因果合并数学（纯 JVM）。
 *
 * 规则只有三条：
 * 1. 每个版本是一条「整条记录」的因果事件：设备号 + 序号 + 版本向量。
 * 2. 同一待办下，向量覆盖（component-wise ≥）别人的版本把旧版本盖住；互相都不覆盖 = 并发。
 * 3. 并发的 head 内容相同 → 没有歧义（来源不参与比较）；内容不同 → 冲突，一个都不丢。
 *    冲突未选之前，本机账本停在所有 head 的共同祖先（没有共同祖先就不显示），绝不猜一方。
 * 4. 用户选定后产生一个向量覆盖所有旧分支的新版本；之后再合并自然收敛。
 *
 * 决定因果关系只看版本向量，不看手机时钟。
 */
object VersionMath {

    fun covers(a: Map<String, Long>, b: Map<String, Long>): Boolean {
        for ((k, v) in b) {
            if ((a[k] ?: 0L) < v) return false
        }
        return true
    }

    fun join(a: Map<String, Long>, b: Map<String, Long>): Map<String, Long> {
        val out = LinkedHashMap<String, Long>(a)
        for ((k, v) in b) {
            val old = out[k] ?: 0L
            if (v > old) out[k] = v
        }
        return out
    }

    fun joinAll(vectors: List<Map<String, Long>>): Map<String, Long> {
        var out = LinkedHashMap<String, Long>()
        for (v in vectors) out = LinkedHashMap(join(out, v))
        return out
    }

    /** 新版本自己的向量：所有已知版本的并集，再把自己的序号写进去。 */
    fun extendVector(versions: List<SyncVersion>, deviceId: String, seq: Long): Map<String, Long> {
        val out = LinkedHashMap(joinAll(versions.map { it.vector }))
        val old = out[deviceId] ?: 0L
        out[deviceId] = maxOf(old, seq)
        return out
    }

    /** 陈旧的版本、被删除的版本都不会复活：旧向量不会覆盖新向量。 */
    fun supersedes(candidate: SyncVersion, existing: SyncVersion): Boolean =
        candidate.key != existing.key && candidate.vector != existing.vector &&
            covers(candidate.vector, existing.vector)
}

/**
 * 合并时的账本视图：按待办号保存所有版本。
 * 不变式：key（deviceId:seq）全局唯一，重复的同 key 同内容视为幂等，同 key 不同内容直接拒绝。
 */
class SyncLedger(initial: Collection<SyncVersion> = emptyList()) {

    private val versions = LinkedHashMap<String, SyncVersion>()

    init {
        for (v in initial) add(v)
    }

    fun add(version: SyncVersion): Boolean {
        SyncValidate.version(version)?.let { throw SyncFormatException(it, "invalid version: $it") }
        val existing = versions[version.key]
        if (existing != null) {
            if (existing == version) return false
            throw SyncFormatException("version-collision", "same device/seq with different payload")
        }
        versions[version.key] = version
        return true
    }

    fun addAll(incoming: Collection<SyncVersion>): Int {
        var added = 0
        for (v in incoming) if (add(v)) added++
        return added
    }

    fun all(): List<SyncVersion> =
        versions.values.sortedWith(compareBy({ it.todoId }, { it.deviceId }, { it.seq }))

    fun versionsOf(todoId: String): List<SyncVersion> =
        versions.values.filter { it.todoId == todoId }
            .sortedWith(compareBy({ it.deviceId }, { it.seq }))

    fun todoIds(): List<String> = versions.values.map { it.todoId }.distinct().sorted()

    /** 没被任何别的版本覆盖（且向量不同）的版本 = 并发分支的 head。 */
    fun headsOf(todoId: String): List<SyncVersion> {
        val vs = versionsOf(todoId)
        return vs.filter { a ->
            vs.none { b -> VersionMath.supersedes(b, a) }
        }
    }

    fun heads(): Map<String, List<SyncVersion>> =
        todoIds().associateWith { headsOf(it) }

    /**
     * 共同祖先：被所有 head 覆盖、自己不是 head 的版本里，向量权重最大的那个（并列时按 key 确定性选）。
     * 没有共同祖先时返回 null —— 此时冲突未选前材料化为「不存在」，不猜。
     */
    fun commonBase(todoId: String, heads: List<SyncVersion> = headsOf(todoId)): SyncVersion? {
        if (heads.size <= 1) return null
        val headKeys = heads.map { it.key }.toSet()
        var best: SyncVersion? = null
        var bestWeight = -1L
        for (v in versionsOf(todoId)) {
            if (v.key in headKeys) continue
            if (!heads.all { VersionMath.covers(it.vector, v.vector) }) continue
            val weight = v.vector.values.sum()
            if (weight > bestWeight || (weight == bestWeight && best != null && v.key < best.key)) {
                best = v
                bestWeight = weight
            }
        }
        return best
    }

    fun outcome(todoId: String): TodoOutcome {
        val heads = headsOf(todoId)
        if (heads.isEmpty()) return TodoOutcome(todoId, emptyList(), null, false, null)
        val normalizedHeads = heads.map { it.content.normalized() }
        val first = normalizedHeads[0]
        // 系统日历记录：两个设备各自扫描到同一份共享账号原件时，只有「归属设备」不同 —— 不算冲突；
        // 按版本 key 的固定顺序取一份（所有设备算出来一样），避免永远选不完。
        val sameIgnoringOwner = normalizedHeads.all {
            it == first || (it.isCalendar && first.isCalendar && it.sameSyncedFields(first))
        }
        if (sameIgnoringOwner) {
            val content = heads.sortedWith(compareBy({ it.deviceId }, { it.seq })).first().content.normalized()
            return TodoOutcome(
                todoId = todoId,
                heads = heads,
                content = if (content.present) content else null,
                conflict = false,
                base = null
            )
        }
        val base = commonBase(todoId, heads)
        return TodoOutcome(
            todoId = todoId,
            heads = heads,
            content = base?.content?.normalized()?.takeIf { it.present },
            conflict = true,
            base = base?.content?.normalized()
        )
    }

    fun outcomes(): List<TodoOutcome> = todoIds().map { outcome(it) }

    fun conflicts(): List<TodoOutcome> = outcomes().filter { it.conflict }

    /** 把一组版本放进账本（返回新账本；原账本不动）。 */
    fun merged(incoming: Collection<SyncVersion>): SyncLedger {
        val copies = all() + incoming
        return SyncLedger(copies)
    }

    /** 换 todoId（首次加入空间时把本机同一件事认到对方编号下）。 */
    fun rekey(from: String, to: String): SyncLedger {
        if (from == to) return this
        val copies = all().map { if (it.todoId == from) it.withTodoId(to) else it }
        return SyncLedger(copies)
    }

    /** 用户选定了某个 head：生成覆盖所有旧分支的新版本并加入账本。 */
    fun resolve(todoId: String, chosenKey: String, deviceId: String, seq: Long): SyncVersion {
        val outcome = outcome(todoId)
        require(outcome.conflict) { "todo is not in conflict" }
        val chosen = outcome.heads.firstOrNull { it.key == chosenKey }
            ?: throw SyncFormatException("bad-choice", "chosen version is not a current head")
        val version = SyncVersion(
            todoId = todoId,
            deviceId = deviceId,
            seq = seq,
            vector = VersionMath.extendVector(versionsOf(todoId), deviceId, seq),
            content = chosen.content.normalized()
        )
        add(version)
        return version
    }

    /** 本地新增/修改/删除：生成一条覆盖当前所有 head 的新版本。 */
    fun localVersion(todoId: String, content: TodoContent, deviceId: String, seq: Long): SyncVersion {
        val version = SyncVersion(
            todoId = todoId,
            deviceId = deviceId,
            seq = seq,
            vector = VersionMath.extendVector(versionsOf(todoId), deviceId, seq),
            content = content.normalized()
        )
        add(version)
        return version
    }
}

/**
 * 本地写账之前先问它：这次本地新增/修改/删除能不能写版本？
 *
 * 关键约束（H3）：待办还在冲突里（并发 head 内容不同、还没人选）时，**拒绝**任何本地写入。
 * 旧实现会把所有 head 的向量并起来再 +1，等于悄悄替用户选了一边、其他分支从 head 里消失。
 * 现在返回 CONFLICT_BLOCKED，由 SyncLocalHook 抛 SyncWriteRejectedException → TodoStore 回滚账本事务，
 * 调用处给出「先处理同步冲突」的可见提示。
 *
 * UNCHANGED 表示「内容没变，不用写版本」，和写入失败是两回事（M5）。
 */
object LocalWritePolicy {
    enum class Decision { WRITE, UNCHANGED, CONFLICT_BLOCKED }

    fun decide(ledger: SyncLedger, todoId: String, newContent: TodoContent): Decision {
        val content = newContent.normalized()
        val outcome = ledger.outcome(todoId)
        if (outcome.conflict) return Decision.CONFLICT_BLOCKED
        if (outcome.heads.isEmpty()) return Decision.WRITE
        if (outcome.heads.all { it.content.normalized() == content }) return Decision.UNCHANGED
        return Decision.WRITE
    }
}

/**
 * 改日历之前的纯逻辑预检（B1）——必须在动系统日历之前、同一 SyncGate 下调用。
 * 返回 null = 允许继续（不改版本的 no-op 或校验通过）；否则是拒绝码，界面/调用处按码给出真实原因。
 */
object LocalWritePrecheck {
    fun upsert(
        enabled: Boolean,
        deviceIdValid: Boolean,
        ledger: SyncLedger,
        todoId: String,
        content: TodoContent
    ): String? {
        if (!enabled) return null
        if (!deviceIdValid) return "sync-not-ready"
        val c = content.normalized()
        return when (LocalWritePolicy.decide(ledger, todoId, c)) {
            LocalWritePolicy.Decision.UNCHANGED -> null
            LocalWritePolicy.Decision.CONFLICT_BLOCKED -> "conflict-pending"
            LocalWritePolicy.Decision.WRITE -> if (SyncValidate.content(c) != null) "invalid-content" else null
        }
    }

    fun delete(
        enabled: Boolean,
        deviceIdValid: Boolean,
        ledger: SyncLedger,
        todoId: String,
        oldContent: TodoContent
    ): String? = upsert(enabled, deviceIdValid, ledger, todoId, Tombstone.of(oldContent))

    /** 新待办（没有旧版本，不可能冲突）：只做字段校验。 */
    fun create(enabled: Boolean, deviceIdValid: Boolean, content: TodoContent): String? {
        if (!enabled) return null
        if (!deviceIdValid) return "sync-not-ready"
        return if (SyncValidate.content(content.normalized()) != null) "invalid-content" else null
    }
}

/**
 * 一个待办号合并后的结论。
 * - [content]：现在本机账本应呈现的内容（null = 不应存在）；
 * - [conflict]：并发 head 内容不同、还没人选；
 * - [base]：冲突时所有 head 的共同祖先（可能为 null 或墓碑）。
 */
data class TodoOutcome(
    val todoId: String,
    val heads: List<SyncVersion>,
    val content: TodoContent?,
    val conflict: Boolean,
    val base: TodoContent?
)

/** 账本层的增改删计数；预览与真正应用共用同一份计算结果。 */
data class ImportDiff(
    val added: Int,
    val changed: Int,
    val deleted: Int,
    val conflicts: Int,
    val conflictIds: List<String> = emptyList()
)

object LedgerDiff {
    /**
     * @param before 当前本机「还在的」待办：todoId → 规范化内容（present=true）
     * @param after 合并后的 outcomes
     */
    fun diff(before: Map<String, TodoContent>, after: List<TodoOutcome>): ImportDiff {
        val afterById = after.associateBy { it.todoId }
        val ids = LinkedHashSet<String>()
        ids.addAll(before.keys)
        ids.addAll(afterById.keys)
        var added = 0
        var changed = 0
        var deleted = 0
        for (id in ids) {
            val b = before[id]?.normalized()?.takeIf { it.present }
            val a = afterById[id]?.content?.normalized()?.takeIf { it.present }
            when {
                b == null && a != null -> added++
                b != null && a == null -> deleted++
                b != null && a != null && b != a -> changed++
            }
        }
        val conflicts = after.filter { it.conflict }
        return ImportDiff(added, changed, deleted, conflicts.size, conflicts.map { it.todoId })
    }
}

/**
 * 一次导入的完整计划：先算好，给用户预览；确认时必须重新算一遍并比对 [fingerprint]（H2）。
 * fingerprint 是「合并后的版本集合 + 当前账本快照 + 认领映射 + 设备号」的 SHA-256：
 * 预览后本机哪怕只多了一条版本、改了一行账本，摘要就会变，确认会被明确拒绝、要求重新预览。
 */
data class ImportPlan(
    /** 当前本机还在的待办（已按 relabel 映射到合并后的 todoId） */
    val before: Map<String, TodoContent>,
    val outcomes: List<TodoOutcome>,
    val diff: ImportDiff,
    /** 本机被改名的 todoId → 规范 todoId（只含真的改了的本机编号） */
    val rekeys: Map<String, String>,
    /** 所有被改名的 todoId（本机 + 对方）→ 规范 todoId */
    val relabels: Map<String, String>,
    /** 合并后应当落盘的完整版本集合 */
    val mergedVersions: List<SyncVersion>,
    /** 已被接收方可见性/作者门槛过滤、并按规范 id relabel 后本包带来的版本（稳定摘要比较用） */
    val incomingVersions: List<SyncVersion>,
    /** 预览时的本机状态摘要；确认时不一致 → 拒绝（preview-stale） */
    val fingerprint: String
)

/**
 * 导入计划器（纯 JVM）：
 *  - 首次相遇的同标题 + 同开始时间待办，两边都用**与导入先后无关的规范 todoId**：
 *    `min(本机 id, 对方 id)`（字典序）。本机与对方的同名版本都一起改到规范 id 下，
 *    这样 A 先导入 B / B 先导入 A / 两边同时导入再互导新包，最终都收敛且不会 version-collision。
 *  - 只认「标题（去首尾空白）+ 开始时间精确相等」；模糊相似、时间不同、多个候选都不硬合。
 *  - 本地已删除（墓碑）但还留着原字段的账本行也参与首次匹配（M6）。
 */
object ImportPlanner {

    /** 现有账本 / 日历的去重口径：同一种记录，标题去首尾空白、开始时间精确相等。 */
    fun dedupeKey(content: TodoContent): String =
        content.kind + "\u0000" + content.title.trim() + "\u0000" + content.startMillis

    /** 能参与首次认领的「单一状态」内容：未冲突、有 head、还带得出标题和开始时间。 */
    private fun matchableContent(ledger: SyncLedger, id: String, ownOnly: Boolean, deviceId: String): TodoContent? {
        val vs = ledger.versionsOf(id)
        if (vs.isEmpty()) return null
        if (ownOnly) {
            if (vs.any { it.deviceId != deviceId }) return null
        } else {
            if (vs.any { it.deviceId == deviceId }) return null
        }
        val outcome = ledger.outcome(id)
        if (outcome.conflict) return null
        if (outcome.heads.isEmpty()) return null
        val content = outcome.heads[0].content.normalized()
        if (content.title.trim().isEmpty() || content.startMillis == 0L) return null
        return content
    }

    fun plan(
        localVersions: Collection<SyncVersion>,
        localActive: List<Pair<String, TodoContent>>,
        incoming: Collection<SyncVersion>,
        deviceId: String
    ): ImportPlan {
        SyncValidate.versions(localVersions.toList())?.let { throw SyncFormatException(it) }
        SyncValidate.versions(incoming.toList())?.let { throw SyncFormatException(it) }

        val local = SyncLedger(localVersions)
        val remote = SyncLedger(incoming)

        // 本机「从未与别人合过」的待办：全部版本都是本机设备产生的。
        val soloIds = local.todoIds().filter { id ->
            val vs = local.versionsOf(id)
            vs.isNotEmpty() && vs.all { it.deviceId == deviceId }
        }

        // 对方已经替本机认领过 → 对方包里出现我们的 version key（同一 deviceId:seq）但在别的 todoId 下。
        // 这种按「key 落在哪个对方 todoId」直接认领，不看对方 outcome 是否冲突。
        val incomingIdByKey = HashMap<String, String>()
        for (v in incoming) incomingIdByKey[v.key] = v.todoId
        val overlapTargets = LinkedHashMap<String, String>()
        for (id in soloIds) {
            val targets = local.versionsOf(id).mapNotNull { incomingIdByKey[it.key] }.toSet()
            if (targets.size == 1) overlapTargets[id] = targets.first()
        }
        val overlapCounts = overlapTargets.values.groupingBy { it }.eachCount()

        // 按「标题 + 开始时间」exact 口径的首次认领（不含已经通过 key overlap 认领的）。
        val localSolo = LinkedHashMap<String, String>() // dedupeKey -> todoId
        val localSoloDuplicates = HashSet<String>()
        for (id in soloIds) {
            if (overlapTargets.containsKey(id)) continue
            val content = matchableContent(local, id, ownOnly = true, deviceId = deviceId) ?: continue
            val key = dedupeKey(content)
            if (localSolo.containsKey(key)) localSoloDuplicates.add(key) else localSolo[key] = id
        }
        for (key in localSoloDuplicates) localSolo.remove(key)

        // 对方包里能按标题+开始时间认识的待办（不管里面有没有带本机版本：别的设备可能已经把本机版本带回）。
        val remoteCandidates = LinkedHashMap<String, MutableList<String>>() // dedupeKey -> todoIds
        for (id in remote.todoIds()) {
            val content = matchableContent(remote, id, ownOnly = false, deviceId = deviceId) ?: continue
            remoteCandidates.getOrPut(dedupeKey(content)) { ArrayList() }.add(id)
        }

        // 规范 todoId = min(本机 id, 对方 id)：两边各算各的，结果必然一样，与导入先后无关。
        val relabels = LinkedHashMap<String, String>()
        val rekeys = LinkedHashMap<String, String>()
        val usedRemote = HashSet<String>()
        fun adopt(localId: String, remoteId: String) {
            val canonical = if (localId <= remoteId) localId else remoteId
            if (localId != canonical) {
                relabels[localId] = canonical
                rekeys[localId] = canonical
            }
            if (remoteId != canonical) relabels[remoteId] = canonical
        }
        for ((localId, remoteId) in overlapTargets) {
            // 多个本机编号撞到同一个对方编号时不猜，跳过（宁可不认领也不乱合）
            if (overlapCounts[remoteId] != 1) continue
            if (usedRemote.add(remoteId)) adopt(localId, remoteId)
        }
        for ((key, localId) in localSolo) {
            val matches = remoteCandidates[key] ?: continue
            if (matches.size != 1) continue
            val remoteId = matches[0]
            if (remoteId in usedRemote) continue
            if (!usedRemote.add(remoteId)) continue
            adopt(localId, remoteId)
        }

        fun relabel(v: SyncVersion): SyncVersion {
            val target = relabels[v.todoId]
            return if (target != null) v.withTodoId(target) else v
        }

        // 本机版本和对方版本一起改到规范 id 下再合并（all() 已按 todoId/deviceId/seq 排序，结果是确定的）。
        val incomingRelabeled = incoming.map(::relabel)
        val merged = SyncLedger(local.all().map(::relabel) + incomingRelabeled)
        val outcomes = merged.outcomes()

        // before：当前本机还在的待办；映射到 relabel 后的编号。
        val before = LinkedHashMap<String, TodoContent>()
        for ((syncId, content) in localActive) {
            val mapped = relabels[syncId] ?: syncId
            before[mapped] = content.normalized()
        }
        val diff = LedgerDiff.diff(before, outcomes)
        val mergedAll = merged.all()
        return ImportPlan(
            before = before,
            outcomes = outcomes,
            diff = diff,
            rekeys = rekeys,
            relabels = relabels,
            mergedVersions = mergedAll,
            incomingVersions = incomingRelabeled,
            fingerprint = SyncDigest.planFingerprint(mergedAll, before, rekeys, deviceId)
        )
    }
}

/** 预览 / 确认之间的状态指纹（H2）。只做摘要，不存正文。 */
object SyncDigest {
    fun sha256Hex(bytes: ByteArray): String =
        SyncIds.hex(java.security.MessageDigest.getInstance("SHA-256").digest(bytes))

    fun planFingerprint(
        merged: List<SyncVersion>,
        before: Map<String, TodoContent>,
        rekeys: Map<String, String>,
        deviceId: String
    ): String {
        val md = java.security.MessageDigest.getInstance("SHA-256")
        fun bytesOf(v: ByteArray) {
            md.update(byteArrayOf((v.size ushr 24).toByte(), (v.size ushr 16).toByte(), (v.size ushr 8).toByte(), v.size.toByte()))
            md.update(v)
        }
        fun str(s: String) = bytesOf(s.toByteArray(Charsets.UTF_8))
        str("bellnote-import-plan-v1")
        str(deviceId)
        bytesOf(SyncSnapshot.encode(merged))
        for (id in before.keys.sorted()) {
            str(id)
            val c = before.getValue(id).normalized()
            str(if (c.present) "1" else "0")
            str(c.title)
            str(c.startMillis.toString())
            str(c.durationMinutes.toString())
            str(c.note ?: "\u0000")
            str(c.repeat)
        }
        for (k in rekeys.keys.sorted()) {
            str(k)
            str(rekeys.getValue(k))
        }
        return SyncIds.hex(md.digest())
    }
}

package com.bellnote.data

/**
 * 权限分级规则（纯 Kotlin，不碰 Android，方便 JVM 单测）。
 *
 * 三档口径：必需=日历读写；建议=通知；可选=读取相册、截屏服务（无障碍）、电池/自启动。
 * 只有必需项未开会用红色/拦下一步；可选未开在体检里是 OK，不计入首页「可优化」。
 */
object PermissionTiers {

    enum class Tier {
        REQUIRED,
        RECOMMENDED,
        OPTIONAL
    }

    /** 引导/权限列表里的状态标签。 */
    fun stateLabel(tier: Tier, enabled: Boolean): String = when {
        enabled -> "已开启"
        tier == Tier.REQUIRED -> "未开启"
        tier == Tier.RECOMMENDED -> "建议开启"
        else -> "未开启（可选）"
    }

    /** 未开启时是否用红色警告；建议/可选都不用红色。 */
    fun warnsWhenOff(tier: Tier): Boolean = tier == Tier.REQUIRED

    /** 体检项状态：必需未开=BAD，建议未开=WARN，可选未开=OK（不拉高首页灯）。 */
    fun healthStatus(tier: Tier, enabled: Boolean): HealthCheck.Status = when {
        enabled -> HealthCheck.Status.OK
        tier == Tier.REQUIRED -> HealthCheck.Status.BAD
        tier == Tier.RECOMMENDED -> HealthCheck.Status.WARN
        else -> HealthCheck.Status.OK
    }

    /** 是否计入首页「可优化」/ pending。 */
    fun countsAsPending(tier: Tier, enabled: Boolean): Boolean =
        healthStatus(tier, enabled).weight >= HealthCheck.Status.WARN.weight

    /** 新手引导「下一步」是否被该档权限拦住。 */
    fun blocksNext(tier: Tier): Boolean = tier == Tier.REQUIRED
}

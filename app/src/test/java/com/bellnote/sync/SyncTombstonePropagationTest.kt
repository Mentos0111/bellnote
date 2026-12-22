package com.bellnote.sync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 2026-12-23：创建者删掉后，其他设备的副本也要跟着删；创建者自己的原件仍受保护。 */
class SyncTombstonePropagationTest {

    private val phone = "a".repeat(32)
    private val tablet = "b".repeat(32)

    @Test
    fun syncCopy_isAlwaysDeleted() {
        assertTrue(SyncAccessRules.shouldApplyRemoteTombstone(true, tablet, phone, false))
        assertTrue(SyncAccessRules.shouldApplyRemoteTombstone(true, phone, phone, false))
    }

    @Test
    fun otherDevices_manualCopy_isDeletedWhenCreatorDeletes() {
        assertTrue("非创建者设备也要跟着删", SyncAccessRules.shouldApplyRemoteTombstone(false, tablet, phone, false))
    }

    @Test
    fun creatorOriginal_isProtectedFromSomeoneElsesTombstone() {
        assertFalse(SyncAccessRules.shouldApplyRemoteTombstone(false, phone, phone, false))
    }

    @Test
    fun locallyAuthoredTombstone_alwaysWins() {
        assertTrue(SyncAccessRules.shouldApplyRemoteTombstone(false, phone, phone, true))
    }

    @Test
    fun legacyUnknownCreator_keepsProtection() {
        assertFalse(SyncAccessRules.shouldApplyRemoteTombstone(false, tablet, "", false))
    }
}

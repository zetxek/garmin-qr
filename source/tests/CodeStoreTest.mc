import Toybox.Lang;
import Toybox.Test;
import Toybox.Application;
import Toybox.Application.Storage;

// ------------------------------------------------------------------ type normalisation

(:test)
function typeFromSettingsStringIsNormalised(logger as Test.Logger) as Boolean {
    TestSupport.assertStringEquals(CodeStore.normaliseType("0"), CodeStore.TYPE_QR, "\"0\"");
    TestSupport.assertStringEquals(CodeStore.normaliseType("1"), CodeStore.TYPE_BARCODE, "\"1\"");
    return true;
}

//! The settings editor can hand the list value back as a Number, and `Number.equals("1")` is
//! false — which is why a code saved as a barcode used to render as a QR code.
(:test)
function typeFromSettingsNumberIsNormalised(logger as Test.Logger) as Boolean {
    TestSupport.assertStringEquals(CodeStore.normaliseType(0), CodeStore.TYPE_QR, "Number 0");
    TestSupport.assertStringEquals(CodeStore.normaliseType(1), CodeStore.TYPE_BARCODE, "Number 1");
    return true;
}

(:test)
function typeFromLegacyWordsIsNormalised(logger as Test.Logger) as Boolean {
    TestSupport.assertStringEquals(CodeStore.normaliseType("barcode"), CodeStore.TYPE_BARCODE, "\"barcode\"");
    TestSupport.assertStringEquals(CodeStore.normaliseType("qr"), CodeStore.TYPE_QR, "\"qr\"");
    return true;
}

(:test)
function typeFromGarbageFallsBackToQr(logger as Test.Logger) as Boolean {
    TestSupport.assertStringEquals(CodeStore.normaliseType(null), CodeStore.TYPE_QR, "null");
    TestSupport.assertStringEquals(CodeStore.normaliseType("nonsense"), CodeStore.TYPE_QR, "garbage");
    return true;
}

// ------------------------------------------------------------------ cache invalidation

//! Regression test for the defect behind "codes never load".
//!
//! Cache validity used to be decided with `text != cachedText`. `!=` on Monkey C Strings is
//! reference inequality, so it was always true: every load discarded the whole image cache and
//! queued a fresh download for every code. This asserts that an unchanged code keeps its image.
(:test)
function cacheStaysValidWhenNothingChanged(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_BARCODE);
    CodeStore.putImage(0, TestSupport.sampleBitmap());

    Test.assertMessage(CodeStore.isCacheValid(0), "cache should still be valid after a no-op reload");
    Test.assertMessage(CodeStore.cachedImage(0) != null, "cached image should be returned");
    return true;
}

(:test)
function cacheIsInvalidatedWhenTextChanges(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());
    Test.assertMessage(CodeStore.isCacheValid(0), "precondition: cache is valid");

    CodeStore.save(0, "Gym", "MEMBER-99999", CodeStore.TYPE_QR);

    Test.assertMessage(!CodeStore.isCacheValid(0), "changing the text must invalidate the image");
    Test.assertMessage(CodeStore.cachedImage(0) == null, "stale image must not be served");
    return true;
}

(:test)
function cacheIsInvalidatedWhenTypeChanges(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());

    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_BARCODE);

    Test.assertMessage(!CodeStore.isCacheValid(0), "switching QR -> barcode must refetch the image");
    return true;
}

(:test)
function changingTitleKeepsTheCachedImage(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());

    CodeStore.save(0, "Fitness club", "MEMBER-12345", CodeStore.TYPE_QR);

    Test.assertMessage(CodeStore.isCacheValid(0), "the title is not encoded, so the image still applies");
    return true;
}

// ------------------------------------------------------------------ slot lifecycle

//! Deleting used to leave `qr_image_N` behind, so the next code added reused slot N and came up
//! showing the deleted code's image.
(:test)
function deletingASlotAlsoDropsItsImage(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());

    CodeStore.deleteSlot(0);
    Test.assertMessage(Storage.getValue(CodeStore.imageKey(0)) == null, "cached image must be deleted too");

    CodeStore.save(0, "Library", "CARD-77", CodeStore.TYPE_QR);
    Test.assertMessage(!CodeStore.isCacheValid(0), "a reused slot must not inherit the old image");
    Test.assertMessage(CodeStore.cachedImage(0) == null, "a reused slot must not serve the old image");
    return true;
}

(:test)
function occupiedSlotsSkipsHoles(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(1, "B", "bbb", CodeStore.TYPE_QR);
    CodeStore.save(2, "C", "ccc", CodeStore.TYPE_QR);
    CodeStore.deleteSlot(1);

    var slots = CodeStore.occupiedSlots();
    Test.assertEqualMessage(slots.size(), 2, "two codes should remain");
    Test.assertEqualMessage(slots[0], 0, "first remaining slot");
    Test.assertEqualMessage(slots[1], 2, "hole at 1 should be skipped");
    Test.assertEqualMessage(CodeStore.nextFreeSlot(), 1, "the hole should be reused first");
    Test.assertEqualMessage(CodeStore.firstSlot(), 0, "glance shows the first code");
    return true;
}

//! "Date added" is the default: order must match `occupiedSlots()` until another sort is chosen.
(:test)
function orderedSlotsMatchesSlotOrderByDefault(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Zebra", "zzz", CodeStore.TYPE_QR);
    CodeStore.save(1, "Alpha", "aaa", CodeStore.TYPE_QR);

    var slots = CodeStore.orderedSlots();
    Test.assertEqualMessage(slots[0], 0, "slot order is unchanged for Date added");
    Test.assertEqualMessage(slots[1], 1, "slot order is unchanged for Date added");
    return true;
}

(:test)
function orderedSlotsSortsByTitleCaseInsensitively(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    CodeStore.save(0, "zebra", "zzz", CodeStore.TYPE_QR);
    CodeStore.save(1, "Alpha", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(2, "bravo", "bbb", CodeStore.TYPE_QR);

    var slots = CodeStore.orderedSlots();
    Test.assertEqualMessage(slots.size(), 3, "all codes are still present");
    Test.assertEqualMessage(slots[0], 1, "Alpha sorts first, case-insensitively");
    Test.assertEqualMessage(slots[1], 2, "bravo sorts second");
    Test.assertEqualMessage(slots[2], 0, "zebra sorts last");
    return true;
}

//! Insertion sort must not reorder codes that compare equal -- most commonly two untitled codes.
(:test)
function orderedSlotsIsStableForEqualTitles(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    CodeStore.save(0, null, "first-untitled", CodeStore.TYPE_QR);
    CodeStore.save(1, null, "second-untitled", CodeStore.TYPE_QR);
    CodeStore.save(2, "Alpha", "aaa", CodeStore.TYPE_QR);

    var slots = CodeStore.orderedSlots();
    Test.assertEqualMessage(slots[0], 2, "Alpha still sorts first");
    Test.assertEqualMessage(slots[1], 0, "the two untitled codes keep their original slot order");
    Test.assertEqualMessage(slots[2], 1, "the two untitled codes keep their original slot order");
    return true;
}

(:test)
function orderedSlotsSortsByCodeTextCaseInsensitively(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, SortOrder.CODE);
    CodeStore.save(0, "Alpha", "zzz", CodeStore.TYPE_QR);
    CodeStore.save(1, "Zulu", "AAA", CodeStore.TYPE_QR);
    CodeStore.save(2, null, "bbb", CodeStore.TYPE_QR);

    var slots = CodeStore.orderedSlots();
    Test.assertEqualMessage(slots[0], 1, "AAA sorts first, regardless of title");
    Test.assertEqualMessage(slots[1], 2, "bbb sorts second, even without a title");
    Test.assertEqualMessage(slots[2], 0, "zzz sorts last");
    return true;
}

//! A stored value that is not one of the known sort orders must fall back to "Date added".
(:test)
function unknownSortOrderFallsBackToDate(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, 99);
    Test.assertEqualMessage(SortOrder.current(), SortOrder.DATE, "out-of-range value is ignored");
    return true;
}

//! The glance shows the first code of the list, whatever the sort: it must agree with
//! `orderedSlots()` in every mode.
(:test)
function firstSlotFollowsTheSortOrder(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Test.assertEqualMessage(CodeStore.firstSlot(), -1, "no codes, nothing for the glance");

    CodeStore.save(0, "Pizza", "ccc111", CodeStore.TYPE_QR);
    CodeStore.save(1, "apple", "zzz999", CodeStore.TYPE_QR);
    CodeStore.save(2, null, "bbb222", CodeStore.TYPE_QR);
    CodeStore.save(3, "Zebra", "aaa000", CodeStore.TYPE_QR);

    Test.assertEqualMessage(CodeStore.firstSlot(), 0, "Date added: the first slot");

    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    Test.assertEqualMessage(CodeStore.firstSlot(), 1, "Title: apple, case-insensitively");
    Test.assertEqualMessage(CodeStore.firstSlot(), CodeStore.orderedSlots()[0], "agrees with the list");

    Application.Properties.setValue(SortOrder.SETTING, SortOrder.CODE);
    Test.assertEqualMessage(CodeStore.firstSlot(), 3, "Code: aaa000");
    Test.assertEqualMessage(CodeStore.firstSlot(), CodeStore.orderedSlots()[0], "agrees with the list");
    return true;
}

//! Untitled codes sort last, so the glance must prefer a titled code -- and when none has a title,
//! keep the lowest slot, as the stable sort does.
(:test)
function firstSlotSkipsUntitledCodesWhenSortingByTitle(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    CodeStore.save(0, null, "first-untitled", CodeStore.TYPE_QR);
    CodeStore.save(1, null, "second-untitled", CodeStore.TYPE_QR);
    Test.assertEqualMessage(CodeStore.firstSlot(), 0, "all untitled: lowest slot");

    CodeStore.save(2, "Alpha", "aaa", CodeStore.TYPE_QR);
    Test.assertEqualMessage(CodeStore.firstSlot(), 2, "a titled code beats untitled ones");
    return true;
}

//! The cached glance image belongs to one code. Changing the sort changes which code the glance
//! shows, so the cache must stop matching and be fetched again.
(:test)
function changingTheSortInvalidatesTheGlanceCache(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Pizza", "ccc111", CodeStore.TYPE_QR);
    CodeStore.save(1, "apple", "zzz999", CodeStore.TYPE_QR);
    Storage.setValue(CodeStore.GLANCE_IMAGE, "image");
    Storage.setValue(CodeStore.GLANCE_META_TEXT, "ccc111");
    Storage.setValue(CodeStore.GLANCE_META_TYPE, CodeStore.TYPE_QR);
    Test.assertMessage(CodeStore.isGlanceCacheValid(), "cached for the first slot under Date added");

    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    Test.assertMessage(!CodeStore.isGlanceCacheValid(), "the glance now shows another code");
    return true;
}

(:test)
function orderedSlotsSkipsHolesSameAsOccupiedSlots(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    CodeStore.save(0, "Charlie", "ccc", CodeStore.TYPE_QR);
    CodeStore.save(1, "Alpha", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(2, "Bravo", "bbb", CodeStore.TYPE_QR);
    CodeStore.deleteSlot(0);

    var slots = CodeStore.orderedSlots();
    Test.assertEqualMessage(slots.size(), 2, "the deleted slot is excluded");
    Test.assertEqualMessage(slots[0], 1, "Alpha sorts first");
    Test.assertEqualMessage(slots[1], 2, "Bravo sorts second");
    return true;
}

(:test)
function emptyTextIsNotSaved(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Test.assertMessage(!CodeStore.save(0, "Nothing", "", CodeStore.TYPE_QR), "empty text should report failure");
    Test.assertMessage(CodeStore.getText(0) == null, "an empty code is not a code");
    Test.assertEqualMessage(CodeStore.count(), 0, "nothing should have been stored");
    return true;
}

(:test)
function saveReportsSuccess(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Test.assertMessage(
        CodeStore.save(0, "Gym", "MEMBER-12345", CodeStore.TYPE_QR), "a valid save should report success");
    return true;
}

// ------------------------------------------------------------------ settings editor

//! The property ids are built in code but declared in properties.xml, so a slot that was declared
//! in only one of the two would throw here.
(:test)
function everyPhoneSlotIsDeclared(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    for (var slot = 0; slot < CodeStore.PHONE_CODES; slot++) {
        TestSupport.phoneSaves(slot, "Title " + slot, "text-" + slot, slot % 2);
    }
    Test.assertMessage(CodeStore.adoptProperties(), "ten new codes are a change");
    Test.assertEqualMessage(CodeStore.count(), CodeStore.PHONE_CODES, "every entry became a code");
    for (var slot = 0; slot < CodeStore.PHONE_CODES; slot++) {
        TestSupport.assertStringEquals(CodeStore.getText(slot), "text-" + slot, "text of slot " + slot);
        TestSupport.assertStringEquals(CodeStore.getTitle(slot), "Title " + slot, "title of slot " + slot);
        Test.assertEqualMessage(CodeStore.isBarcode(slot), slot % 2 == 1, "type of slot " + slot);
    }
    return true;
}

//! What is on the watch shows up in the phone's settings, slot by slot, and a slot emptied on the
//! watch is emptied there too.
(:test)
function publishingMirrorsTheSlots(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, null, "aaa", CodeStore.TYPE_QR);
    CodeStore.save(1, "B", "bbb", CodeStore.TYPE_BARCODE);
    CodeStore.save(2, "C", "ccc", CodeStore.TYPE_QR);
    CodeStore.publishProperties();

    TestSupport.assertStringEquals(CodeStore.phoneText(0), "aaa", "slot 0 text");
    TestSupport.assertStringEquals(CodeStore.phoneTitle(0), "", "a missing title is published as empty");
    TestSupport.assertStringEquals(CodeStore.phoneTitle(1), "B", "slot 1 title");
    TestSupport.assertStringEquals(CodeStore.phoneType(1), CodeStore.TYPE_BARCODE, "slot 1 type");

    CodeStore.deleteSlot(1);
    CodeStore.publishProperties();
    TestSupport.assertStringEquals(CodeStore.phoneText(1), "", "the deleted code is gone from the phone");
    TestSupport.assertStringEquals(CodeStore.phoneTitle(1), "", "and so is its title");
    TestSupport.assertStringEquals(CodeStore.phoneText(2), "ccc", "the code after it stays where it was");
    return true;
}

(:test)
function adoptingSettingsOverwritesStorage(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Old", "old-value", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());
    TestSupport.phoneSaves(0, "New", "new-value", 1);

    Test.assertMessage(CodeStore.adoptProperties(), "adopting a different code reports a change");
    TestSupport.assertStringEquals(CodeStore.getText(0), "new-value", "text");
    TestSupport.assertStringEquals(CodeStore.getTitle(0), "New", "title");
    TestSupport.assertStringEquals(CodeStore.getType(0), CodeStore.TYPE_BARCODE, "type");
    Test.assertMessage(!CodeStore.isCacheValid(0), "the old image must not survive");
    Test.assertMessage(!CodeStore.adoptProperties(), "adopting the same settings again changes nothing");
    return true;
}

//! Editing one code should not cost every other code its image — offline, that used to leave
//! the user with nothing at all.
(:test)
function adoptingSettingsKeepsUnchangedImages(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(1, "B", "bbb", CodeStore.TYPE_QR);
    CodeStore.putImage(0, TestSupport.sampleBitmap());
    CodeStore.putImage(1, TestSupport.sampleBitmap());
    CodeStore.publishProperties();

    TestSupport.phoneSaves(1, "B", "bbb-edited", 0);
    CodeStore.adoptProperties();

    Test.assertMessage(CodeStore.isCacheValid(0), "the untouched code keeps its image");
    Test.assertMessage(!CodeStore.isCacheValid(1), "the edited code loses its image");
    return true;
}

(:test)
function adoptingSettingsRemovesCodesDeletedOnThePhone(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(1, "B", "bbb", CodeStore.TYPE_QR);
    CodeStore.publishProperties();

    TestSupport.phoneSaves(0, "A", "", 0);
    CodeStore.adoptProperties();

    Test.assertMessage(CodeStore.getText(0) == null, "the code emptied on the phone is gone");
    TestSupport.assertStringEquals(CodeStore.getText(1), "bbb", "the other one stays in its slot");
    return true;
}

//! Settings that were never filled in must not read as "delete everything".
(:test)
function emptySettingsNeverWipeTheWatch(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    Test.assertMessage(!CodeStore.adoptProperties(), "nothing to adopt");
    Test.assertEqualMessage(CodeStore.count(), 1, "the code is still there");
    return true;
}

//! The phone only knows the first ten slots, so it cannot be asking to delete the others.
(:test)
function codesPastThePhonesReachAreLeftAlone(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    CodeStore.save(CodeStore.PHONE_CODES, "Watch only", "zzz", CodeStore.TYPE_QR);
    CodeStore.publishProperties();
    CodeStore.reconcile();
    TestSupport.phoneSaves(0, "A", "edited", 0);
    CodeStore.adoptProperties();

    TestSupport.assertStringEquals(CodeStore.getText(0), "edited", "the phone's edit arrived");
    TestSupport.assertStringEquals(CodeStore.getText(CodeStore.PHONE_CODES), "zzz", "the eleventh code survived");
    return true;
}

//! Codes added on the watch when the settings editor has never been used must reach the phone.
(:test)
function reconcilePublishesWatchOnlyCodes(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Watch", "added-on-watch", CodeStore.TYPE_QR);
    CodeStore.reconcile();
    TestSupport.assertStringEquals(CodeStore.phoneText(0), "added-on-watch", "the watch code is published");
    return true;
}

//! A code that could not be published is missing from the phone's settings. The next start must
//! not take that for a deletion.
(:test)
function aFailedPublishIsRetriedNotAdopted(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "A", "aaa", CodeStore.TYPE_QR);
    CodeStore.publishProperties();
    CodeStore.save(1, "B", "bbb", CodeStore.TYPE_QR);
    CodeStore.setPendingPublishes([1] as Array<Number>);
    TestSupport.phoneSaves(0, "A", "edited", 0);

    CodeStore.reconcile();

    Test.assertEqualMessage(CodeStore.count(), 2, "both codes are still on the watch");
    TestSupport.assertStringEquals(CodeStore.phoneText(1), "bbb", "and the second reached the phone");
    TestSupport.assertStringEquals(CodeStore.getText(0), "edited", "an edit to another slot is adopted");
    Test.assertMessage(Storage.getValue(CodeStore.PUBLISH_PENDING) == null, "nothing left to retry");
    return true;
}

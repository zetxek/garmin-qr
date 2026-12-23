import Toybox.Lang;
import Toybox.Test;
import Toybox.Application;
import Toybox.Application.Storage;

//! Upgrade tests.
//!
//! The thing that must never happen is an existing user opening the new release and finding
//! their codes gone, so each of these builds storage the way an older release actually wrote it
//! -- word type values, per-slot timestamps, an offline queue, `codesList` entries carrying an
//! undeclared timestamp key -- and checks what survives.

//! The codes themselves have to come through untouched.
(:test)
function upgradeKeepsExistingCodes(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    Test.assertMessage(Migration.run(), "an old install migrates");

    Test.assertEqualMessage(CodeStore.count(), 3, "all three codes survived");
    TestSupport.assertStringEquals(CodeStore.getText(0),
        "https://example.com/pass?id=42&type=member", "code 1 text");
    TestSupport.assertStringEquals(CodeStore.getTitle(0), "Gym card", "code 1 title");
    TestSupport.assertStringEquals(CodeStore.getText(1), "MEMBER 12345", "code 2 text");
    TestSupport.assertStringEquals(CodeStore.getTitle(1), "Loyalty", "code 2 title");
    TestSupport.assertStringEquals(CodeStore.getText(2), "PLAIN", "code 3 text");

    logger.debug("all codes preserved across the upgrade");
    return true;
}

//! Legacy type values are rewritten in canonical form, so a barcode stays a barcode.
(:test)
function upgradeNormalisesLegacyTypeValues(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    Migration.run();

    TestSupport.assertStringEquals(Storage.getValue(CodeStore.typeKey(0)) as String,
        CodeStore.TYPE_QR, "the word 'qr' became \"0\" on disk");
    TestSupport.assertStringEquals(Storage.getValue(CodeStore.typeKey(1)) as String,
        CodeStore.TYPE_BARCODE, "the word 'barcode' became \"1\" on disk");
    TestSupport.assertStringEquals(Storage.getValue(CodeStore.typeKey(2)) as String,
        CodeStore.TYPE_BARCODE, "the Number 1 became \"1\" on disk");

    Test.assertMessage(!CodeStore.isBarcode(0), "code 1 still reads as a QR code");
    Test.assertMessage(CodeStore.isBarcode(1), "code 2 still reads as a barcode");
    logger.debug("legacy type values normalised without changing meaning");
    return true;
}

//! The array setting the phone could not save is emptied, and the codes show up in the plain
//! settings that replaced it.
(:test)
function upgradeMovesCodesToThePlainSettings(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    Migration.run();

    Test.assertEqualMessage(TestSupport.legacyListSize(), 0, "the old array is empty");
    TestSupport.assertStringEquals(CodeStore.phoneText(0),
        "https://example.com/pass?id=42&type=member", "code 1 text");
    TestSupport.assertStringEquals(CodeStore.phoneTitle(1), "Loyalty", "code 2 title");
    TestSupport.assertStringEquals(CodeStore.phoneType(1), CodeStore.TYPE_BARCODE, "code 2 type");
    TestSupport.assertStringEquals(CodeStore.phoneText(2), "PLAIN", "code 3 text");

    CodeStore.reconcile();
    Test.assertEqualMessage(CodeStore.count(), 3, "and the first start after it changes nothing");
    return true;
}

//! Debris from the old download path is cleared so it does not sit in storage forever.
(:test)
function upgradeClearsObsoleteKeys(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    Migration.run();

    Test.assertMessage(Storage.getValue("pendingSyncImages") == null, "old sync queue removed");
    Test.assertMessage(Storage.getValue("lastSyncTime") == null, "old sync timestamp removed");
    Test.assertMessage(Storage.getValue("code_0_timestamp") == null, "per-slot timestamp removed");
    Test.assertMessage(Storage.getValue("last_error_code_0") == null, "old error record removed");
    logger.debug("obsolete keys cleared");
    return true;
}

//! A cached image is the download fallback's cache. Someone who has to switch generation off
//! should not then face a re-download against a service that may still be failing.
(:test)
function upgradeKeepsCachedImagesForTheFallback(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    CodeStore.putImage(0, TestSupport.sampleBitmap());
    Test.assertMessage(CodeStore.isCacheValid(0), "precondition: slot 0 has a cached image");

    Migration.run();

    Test.assertMessage(CodeStore.isCacheValid(0), "the cached image is still there afterwards");
    logger.debug("cached images preserved for the fallback path");
    return true;
}

//! Running twice must not repeat the work, and a fresh install must not be treated as an
//! upgrade at all.
(:test)
function upgradeRunsOnceAndIsSafeOnAFreshInstall(logger as Test.Logger) as Boolean {
    TestSupport.seedLegacyInstall();
    Test.assertMessage(Migration.run(), "the first run migrates");
    Test.assertMessage(!Migration.run(), "the second run is a no-op");
    Test.assertEqualMessage(Migration.storedSchema(), Migration.CURRENT, "schema recorded");

    TestSupport.reset();
    Storage.deleteValue(Migration.SCHEMA_KEY);
    Test.assertMessage(Migration.run(), "a fresh install still stamps the schema");
    Test.assertEqualMessage(CodeStore.count(), 0, "and has no codes to lose");
    Test.assertMessage(!Migration.run(), "and does not migrate again");

    logger.debug("migration is idempotent and safe with no data");
    return true;
}

//! Someone set their codes up on the phone with 0.7.0, never opened the app, and then updated.
(:test)
function codesOnlyInTheOldSettingsSurviveTheUpgrade(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Storage.deleteValue(Migration.SCHEMA_KEY);
    var pushed = [
        TestSupport.legacyEntry("From phone 0", "pushed-0", "0"),
        null,
        TestSupport.legacyEntry("From phone 1", "pushed-1", 1)
    ] as Array;
    Application.Properties.setValue(CodeStore.PROP_CODES, pushed as Application.PropertyValueType);

    // Exactly what App.getInitialView does, in that order.
    Migration.run();
    CodeStore.reconcile();

    Test.assertEqualMessage(CodeStore.count(), 2, "both codes reached Storage");
    TestSupport.assertStringEquals(CodeStore.getText(0), "pushed-0", "code 1 text");
    TestSupport.assertStringEquals(CodeStore.getText(1), "pushed-1", "code 2 text");
    Test.assertMessage(CodeStore.isBarcode(1), "code 2 type");
    TestSupport.assertStringEquals(CodeStore.phoneText(1), "pushed-1", "and the phone shows them");
    return true;
}

//! From 0.1.0 to 0.7.0 the phone's list won over what was on the watch, so an edit saved there
//! before the update has to arrive.
(:test)
function anEditSavedBeforeTheUpgradeIsKept(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Storage.setValue(Migration.SCHEMA_KEY, Migration.SCHEMA_ON_DEVICE_CODES);
    CodeStore.save(0, "Gym", "old-number", CodeStore.TYPE_BARCODE);
    var pushed = [TestSupport.legacyEntry("Gym", "new-number", "1")] as Array;
    Application.Properties.setValue(CodeStore.PROP_CODES, pushed as Application.PropertyValueType);

    Test.assertMessage(Migration.run(), "schema 2 migrates");
    CodeStore.reconcile();

    Test.assertEqualMessage(CodeStore.count(), 1, "still one code");
    TestSupport.assertStringEquals(CodeStore.getText(0), "new-number", "the phone's edit won");
    TestSupport.assertStringEquals(CodeStore.phoneText(0), "new-number", "and is in the new settings");
    return true;
}

//! The updated settings page starts out empty, so someone may type a code into it before opening
//! the app. It must not replace the code that was already in that slot, nor delete the rest.
(:test)
function aCodeTypedBeforeFirstOpeningTheUpdateDisplacesNothing(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Storage.setValue(Migration.SCHEMA_KEY, Migration.SCHEMA_ON_DEVICE_CODES);
    CodeStore.save(0, "Gym", "gym-1", CodeStore.TYPE_BARCODE);
    CodeStore.save(1, "Pool", "pool-1", CodeStore.TYPE_QR);
    TestSupport.phoneSaves(0, "Library", "library-1", 0);

    Migration.run();
    CodeStore.reconcile();

    Test.assertEqualMessage(CodeStore.count(), 3, "all three codes are there");
    TestSupport.assertStringEquals(CodeStore.getText(0), "library-1", "the new code is where it was typed");
    TestSupport.assertStringEquals(CodeStore.getText(1), "pool-1", "the second code did not move");
    TestSupport.assertStringEquals(CodeStore.getText(2), "gym-1", "the first moved to a free slot");
    Test.assertMessage(CodeStore.isBarcode(2), "and is still a barcode");
    TestSupport.assertStringEquals(CodeStore.phoneText(2), "gym-1", "and the phone shows it there");
    return true;
}

//! The same number as a QR code and as a barcode are two different codes.
(:test)
function theSameTextWithAnotherTypeDisplacesNothing(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Storage.setValue(Migration.SCHEMA_KEY, Migration.SCHEMA_ON_DEVICE_CODES);
    CodeStore.save(0, "Gym", "12345", CodeStore.TYPE_BARCODE);
    TestSupport.phoneSaves(0, "", "12345", 0);

    Migration.run();

    Test.assertEqualMessage(CodeStore.count(), 2, "both are there");
    Test.assertMessage(!CodeStore.isBarcode(0), "the QR code is where it was typed");
    Test.assertMessage(CodeStore.isBarcode(1), "the barcode moved to a free slot");
    return true;
}

//! With every slot taken, a code typed before first opening the update waits until one is free.
(:test)
function aCodeWithoutRoomIsKeptUntilThereIsSome(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Storage.setValue(Migration.SCHEMA_KEY, Migration.SCHEMA_ON_DEVICE_CODES);
    for (var slot = 0; slot < CodeStore.MAX_CODES; slot++) {
        CodeStore.save(slot, "", "watch-" + slot, CodeStore.TYPE_QR);
    }
    TestSupport.phoneSaves(0, "Library", "library-1", 1);

    Migration.run();
    CodeStore.reconcile();
    TestSupport.assertStringEquals(CodeStore.getText(0), "watch-0", "the watch's code stays");
    Test.assertEqualMessage(TestSupport.legacyListSize(), 1, "the typed one is kept");

    CodeStore.deleteSlot(4);
    CodeStore.publishProperties();
    CodeStore.reconcile();
    TestSupport.assertStringEquals(CodeStore.getText(4), "library-1", "it gets the free slot");
    Test.assertMessage(CodeStore.isBarcode(4), "with its type");
    TestSupport.assertStringEquals(CodeStore.phoneText(4), "library-1", "and the phone shows it");
    Test.assertEqualMessage(TestSupport.legacyListSize(), 0, "nothing is left waiting");

    CodeStore.reconcile();
    Test.assertEqualMessage(CodeStore.count(), CodeStore.MAX_CODES, "and the next start changes nothing");
    return true;
}

//! More codes can be waiting than there are slots. Making room for one must not drop the rest.
(:test)
function everyKeptCodeSurvivesAPartialImport(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    var kept = [] as Array<Dictionary>;
    for (var i = 0; i < 25; i++) { kept.add(TestSupport.legacyEntry("", "kept-" + i, "0")); }
    CodeStore.keepForLater(kept);

    CodeStore.importKeptCodes();

    Test.assertEqualMessage(CodeStore.count(), CodeStore.MAX_CODES, "every slot is used");
    Test.assertEqualMessage(TestSupport.legacyListSize(), 5, "and the other five still wait");
    return true;
}

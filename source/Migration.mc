import Toybox.Lang;
import Toybox.Application;
import Toybox.Application.Storage;

//! Brings storage written by an older release up to what this one expects.
//!
//! Existing users must not lose their codes, so the code slots themselves keep the same keys
//! they always had (`code_N_text`, `code_N_title`, `code_N_type`) and are never rewritten
//! except to normalise the type value. What this does clean up is the debris earlier releases
//! left behind, and the `codesList` array setting that the phone could not reliably save.
//!
//! Runs once, guarded by a stored schema version, and is cheap enough for the startup slice:
//! a handful of Storage operations over at most twenty slots.
(:app)
module Migration {

    const SCHEMA_KEY = "schemaVersion";

    //! 1 is any release before on-device generation; those installs have no marker at all.
    const SCHEMA_ON_DEVICE_CODES = 2;
    //! The phone's settings went from one array to plain fields.
    const SCHEMA_PLAIN_SETTINGS = 3;
    const CURRENT = SCHEMA_PLAIN_SETTINGS;

    function storedSchema() as Number {
        var value = null;
        try {
            value = Storage.getValue(SCHEMA_KEY);
        } catch (e) {
            value = null;
        }
        return value instanceof Number ? value : 1;
    }

    //! Returns true when it actually migrated something, which is only useful for the tests.
    function run() as Boolean {
        var from = storedSchema();
        if (from >= CURRENT) { return false; }

        Log.debug("[Migration] upgrading storage from schema " + from + " to " + CURRENT);
        if (from < SCHEMA_ON_DEVICE_CODES) {
            toOnDeviceCodes();
        }
        if (from < SCHEMA_PLAIN_SETTINGS) {
            toPlainSettings(from);
        }

        try {
            Storage.setValue(SCHEMA_KEY, CURRENT);
        } catch (e) {
            Log.warn("[Migration] could not record the schema version: " + e.getErrorMessage());
        }
        return true;
    }

    //! Everything that changed between the download-only releases and this one.
    function toOnDeviceCodes() as Void {
        normaliseTypes();
        dropObsoleteKeys();
    }

    //! Move the codes from the `codesList` array to the plain settings that replaced it.
    function toPlainSettings(from as Number) as Void {
        // From 0.1.0 on, `codesList` was what the phone last saved, so it may hold edits made
        // since the app was last open. Before that the two could disagree at random and Storage
        // is what the user saw on the watch -- unless it is empty, which means the codes were
        // set up on the phone and the app was never opened.
        if (from >= SCHEMA_ON_DEVICE_CODES || CodeStore.count() == 0) {
            CodeStore.adoptLegacyList();
        }

        // Nothing reads the array after this. Emptying it frees the space, and an array left in
        // the settings is one more thing for the phone to fail on.
        try {
            Application.Properties.setValue(
                CodeStore.PROP_CODES, [] as Array<Application.PropertyValueType>);
        } catch (e) {
            Log.warn("[Migration] could not empty codesList: " + e.getErrorMessage());
        }

        CodeStore.mergePhoneCodes();
        CodeStore.publishProperties();
    }

    //! Older releases stored the code type in whatever form the settings editor handed over:
    //! the words "qr" and "barcode", or a Number. Reading normalises it anyway, but writing the
    //! canonical value back means the stored data matches the schema from here on.
    function normaliseTypes() as Void {
        for (var slot = 0; slot < CodeStore.MAX_CODES; slot++) {
            if (CodeStore.getText(slot) == null) { continue; }

            var raw = Storage.getValue(CodeStore.typeKey(slot));
            var normalised = CodeStore.normaliseType(raw);
            if (!(raw instanceof String) || !normalised.equals(raw)) {
                Storage.setValue(CodeStore.typeKey(slot), normalised);
                Log.debug("[Migration] slot " + slot + " type " + raw + " -> " + normalised);
            }
        }
    }

    //! Keys earlier releases wrote and nothing reads any more.
    //!
    //! Cached images are deliberately *not* removed. They are the download fallback's cache, and
    //! a user who has to switch generation off should not then face a re-download against a
    //! service that may still be refusing Garmin's image proxy.
    function dropObsoleteKeys() as Void {
        Storage.deleteValue("pendingSyncImages");   // the old offline queue
        Storage.deleteValue("lastSyncTime");

        for (var slot = 0; slot < CodeStore.MAX_CODES; slot++) {
            Storage.deleteValue("code_" + slot + "_timestamp");
            Storage.deleteValue("last_error_code_" + slot);
        }
    }
}

import Toybox.Lang;
import Toybox.Application;
import Toybox.Application.Storage;
import Toybox.WatchUi;

//! The only place that knows how codes are persisted.
//!
//! Two stores are involved and they are not interchangeable:
//!
//!  * `Storage` is the app's own key/value store. It is fast, it survives restarts and it is
//!    the store the app reads from at runtime.
//!  * `Application.Properties` is what the Connect IQ settings editor on the phone shows: a text,
//!    a title and a type for each of the first `PHONE_CODES` slots, `code1Text` being slot 0.
//!    These are plain settings on purpose. Up to 0.7.0 they were one array setting, `codesList`,
//!    and Garmin's phone app is known to lose array settings while reporting success, which was
//!    behind most of the app's one-star reviews. Do not bring the array back.
//!
//! Storage key names are unchanged from 0.0.22 so that upgrading does not lose a user's codes.
//!
//! Annotated `(:glance)` because the glance view reads codes too, and the glance process only
//! links symbols carrying that annotation.
(:glance)
module CodeStore {

    const MAX_CODES = 20;

    const TYPE_QR = "0";
    const TYPE_BARCODE = "1";

    //! How many slots can be edited from the phone. Slots past this exist only on the watch.
    //! Must stay in step with `resources/settings.xml` and `resources/drawables/properties.xml`.
    const PHONE_CODES = 10;

    //! The slots whose phone settings are being written, or whose last write failed. Until they
    //! are published the phone's values for them are stale, so nothing may adopt those.
    const PUBLISH_PENDING = "phonePublishPending";

    //! The array setting used up to 0.7.0, and the keys of its entries. 
    //! After the migration it holds only codes there was no room for yet; see `keepForLater`.
    const PROP_CODES = "codesList";
    const PROP_TEXT = "code_$index_text";
    const PROP_TITLE = "code_$index_title";
    const PROP_TYPE = "code_$index_type";

    const GLANCE_IMAGE = "qr_image_glance_0";
    const GLANCE_META_TEXT = "qr_image_glance_meta_text_0";
    const GLANCE_META_TYPE = "qr_image_glance_meta_type_0";

    // ---------------------------------------------------------------- keys

    function textKey(slot as Number) as String { return "code_" + slot + "_text"; }
    function titleKey(slot as Number) as String { return "code_" + slot + "_title"; }
    function typeKey(slot as Number) as String { return "code_" + slot + "_type"; }
    function imageKey(slot as Number) as String { return "qr_image_" + slot; }
    function metaTextKey(slot as Number) as String { return "qr_image_meta_text_" + slot; }
    function metaTypeKey(slot as Number) as String { return "qr_image_meta_type_" + slot; }

    // ------------------------------------------------------------- reading

    function getText(slot as Number) as String? {
        if (slot < 0 || slot >= MAX_CODES) { return null; }
        var value = Storage.getValue(textKey(slot));
        if (value instanceof String && value.length() > 0) { return value; }
        return null;
    }

    function getTitle(slot as Number) as String {
        var value = Storage.getValue(titleKey(slot));
        if (value instanceof String) { return value; }
        return "";
    }

    //! Coerce whatever is in storage into "0" (QR) or "1" (barcode).
    //!
    //! The settings editor round-trips the `<listEntry value="1">` as either a String or a
    //! Number depending on the device and the Connect IQ version, and `Number.equals("1")` is
    //! false — which is why barcodes used to render as QR codes. Releases before 0.0.10 also
    //! wrote the words "qr" and "barcode". Everything is normalised here, once.
    function normaliseType(raw as Object?) as String {
        if (raw instanceof Number || raw instanceof Long) {
            return raw.toNumber() == 1 ? TYPE_BARCODE : TYPE_QR;
        }
        if (raw instanceof Float || raw instanceof Double) {
            return raw.toNumber() == 1 ? TYPE_BARCODE : TYPE_QR;
        }
        if (raw instanceof String) {
            if (raw.equals(TYPE_BARCODE) || raw.equals("barcode")) { return TYPE_BARCODE; }
            return TYPE_QR;
        }
        return TYPE_QR;
    }

    function getType(slot as Number) as String {
        return normaliseType(Storage.getValue(typeKey(slot)));
    }

    function isBarcode(slot as Number) as Boolean {
        return getType(slot).equals(TYPE_BARCODE);
    }

    //! Storage indices that hold a code, ascending. Slots may be sparse after a delete.
    function occupiedSlots() as Array<Number> {
        var slots = [] as Array<Number>;
        for (var i = 0; i < MAX_CODES; i++) {
            if (getText(i) != null) { slots.add(i); }
        }
        return slots;
    }

    function count() as Number {
        return occupiedSlots().size();
    }

    //! Orders sort keys for `orderedSlots()`: an empty key (an untitled code) always sorts after any
    //! non-empty one, regardless of alphabetical value, and is equal (not less-than) to another
    //! empty key so that the insertion sort below leaves their relative order untouched.
    function compareKeys(a as String, b as String) as Number {
        if (a.equals("") && b.equals("")) { return 0; }
        if (a.equals("")) { return 1; }
        if (b.equals("")) { return -1; }
        return a.compareTo(b);
    }

    function sortKey(slot as Number, order as Number) as String {
        if (order == SortOrder.TITLE) { return getTitle(slot).toLower(); }
        var text = getText(slot);
        return text != null ? text.toLower() : "";
    }

    //! `occupiedSlots()`, ordered by the "Sort by" setting: by title or by code text, or -- for
    //! "Date added" -- the slot order, same as `occupiedSlots()`. Sorting is case-insensitive and
    //! stable -- an insertion sort rather than `Array.sort()`, so that codes sharing a key (notably
    //! ones with no title at all) keep their existing relative order instead of shuffling on every
    //! reload.
    function orderedSlots() as Array<Number> {
        var slots = occupiedSlots();
        var order = SortOrder.current();
        if (order == SortOrder.DATE) { return slots; }

        for (var i = 1; i < slots.size(); i++) {
            var slot = slots[i];
            var key = sortKey(slot, order);
            var j = i - 1;
            while (j >= 0 && compareKeys(sortKey(slots[j], order), key) > 0) {
                slots[j + 1] = slots[j];
                j--;
            }
            slots[j + 1] = slot;
        }
        return slots;
    }

    //! The slot the glance view shows -- the first code in `orderedSlots()` order -- or -1 when
    //! there are no codes. A single pass for the minimum rather than a full sort: the glance
    //! process has little memory and time, and it asks on every draw. Ties keep the lowest slot,
    //! which is what the stable sort in `orderedSlots()` does too.
    function firstSlot() as Number {
        var order = SortOrder.current();
        var best = -1;
        var bestKey = "";
        for (var i = 0; i < MAX_CODES; i++) {
            if (getText(i) == null) { continue; }
            if (order == SortOrder.DATE) { return i; }

            var key = sortKey(i, order);
            if (best < 0 || compareKeys(key, bestKey) < 0) {
                best = i;
                bestKey = key;
            }
        }
        return best;
    }

    function nextFreeSlot() as Number {
        for (var i = 0; i < MAX_CODES; i++) {
            if (getText(i) == null) { return i; }
        }
        return -1;
    }

    // ------------------------------------------------------------- writing

    //! Write a code. Drops the cached image when the encoded content changed, so a slot can
    //! never display the image of whatever used to live in it.
    //!
    //! Returns false if the Object Store is full (`Lang.StorageFullException` -- the platform's
    //! only way of reporting this, since remaining space cannot be queried ahead of time) or any
    //! other write failure occurs. The partial write is then rolled back: a slot that held a code
    //! gets that code back (editing overwrites an occupied slot, so deleting would destroy it);
    //! an empty slot has its keys deleted.
    function save(slot as Number, title as String?, text as String, type as Object?) as Boolean {
        if (slot < 0 || slot >= MAX_CODES) { return false; }
        if (!(text instanceof String) || text.length() == 0) { return false; }

        var normalisedType = normaliseType(type);
        var previousText = getText(slot);
        var previousType = getType(slot);
        var previousTitle = getTitle(slot);

        try {
            Storage.setValue(textKey(slot), text);
            Storage.setValue(titleKey(slot), title == null ? "" : title);
            Storage.setValue(typeKey(slot), normalisedType);
        } catch (e) {
            Log.warn("[CodeStore] could not save slot " + slot + ": " + e.getErrorMessage());
            if (previousText == null) {
                Storage.deleteValue(textKey(slot));
                Storage.deleteValue(titleKey(slot));
                Storage.deleteValue(typeKey(slot));
            } else {
                // Same sizes as before, so these writes fit where the new ones did not.
                Storage.setValue(textKey(slot), previousText);
                Storage.setValue(titleKey(slot), previousTitle);
                Storage.setValue(typeKey(slot), previousType);
            }
            return false;
        }

        var contentChanged = previousText == null
            || !previousText.equals(text)
            || !previousType.equals(normalisedType);
        if (contentChanged) {
            clearImage(slot);
            clearGenerated(slot);
        }
        return true;
    }

    //! Remove a code and everything derived from it. The cached image in particular: leaving it
    //! behind meant the next code added reused the slot and showed the deleted code's image.
    function deleteSlot(slot as Number) as Void {
        if (slot < 0 || slot >= MAX_CODES) { return; }
        Storage.deleteValue(textKey(slot));
        Storage.deleteValue(titleKey(slot));
        Storage.deleteValue(typeKey(slot));
        Storage.deleteValue("code_" + slot + "_timestamp"); // written by releases <= 0.0.22
        Storage.deleteValue("img_error_" + slot);
        clearImage(slot);
        clearGenerated(slot);
    }

    //! The download queue's Storage key. ImageService owns the queue, but Storage keys live
    //! here so a rename cannot silently strand readers on a stale key.
    const PENDING_SLOTS = "pendingImageSlots";

    // --------------------------------------------------------- image cache

    //! True when a stored image exists and was generated from the code currently in the slot.
    //!
    //! The comparison uses `String.equals`. The previous implementation used `!=`, which on
    //! Monkey C Strings is reference inequality and therefore always true — so every load threw
    //! the whole cache away and re-downloaded everything.
    function isCacheValid(slot as Number) as Boolean {
        var text = getText(slot);
        if (text == null) { return false; }

        var metaText = Storage.getValue(metaTextKey(slot));
        if (!(metaText instanceof String) || !metaText.equals(text)) { return false; }

        var metaType = Storage.getValue(metaTypeKey(slot));
        if (!(metaType instanceof String) || !metaType.equals(getType(slot))) { return false; }

        return Storage.getValue(imageKey(slot)) != null;
    }

    function cachedImage(slot as Number) as WatchUi.BitmapResource? {
        if (!isCacheValid(slot)) { return null; }
        return Storage.getValue(imageKey(slot)) as WatchUi.BitmapResource?;
    }

    function putImage(slot as Number, image as WatchUi.BitmapResource?) as Void {
        if (image == null) { return; }
        var text = getText(slot);
        if (text == null) { return; }
        try {
            Storage.setValue(imageKey(slot), image);
            Storage.setValue(metaTextKey(slot), text);
            Storage.setValue(metaTypeKey(slot), getType(slot));
        } catch (e) {
            Log.warn("[CodeStore] could not cache image for slot " + slot + ": " + e.getErrorMessage());
            clearImage(slot);
        }
    }

    function clearImage(slot as Number) as Void {
        Storage.deleteValue(imageKey(slot));
        Storage.deleteValue(metaTextKey(slot));
        Storage.deleteValue(metaTypeKey(slot));
    }

    // --------------------------------------------------- glance image cache

    function isGlanceCacheValid() as Boolean {
        var slot = firstSlot();
        if (slot < 0) { return false; }

        var metaText = Storage.getValue(GLANCE_META_TEXT);
        var text = getText(slot);
        if (!(metaText instanceof String) || text == null || !metaText.equals(text)) { return false; }

        var metaType = Storage.getValue(GLANCE_META_TYPE);
        if (!(metaType instanceof String) || !metaType.equals(getType(slot))) { return false; }

        return Storage.getValue(GLANCE_IMAGE) != null;
    }

    function glanceImage() as WatchUi.BitmapResource? {
        if (!isGlanceCacheValid()) { return null; }
        return Storage.getValue(GLANCE_IMAGE) as WatchUi.BitmapResource?;
    }

    function putGlanceImage(image as WatchUi.BitmapResource?) as Void {
        var slot = firstSlot();
        if (image == null || slot < 0) { return; }
        try {
            Storage.setValue(GLANCE_IMAGE, image);
            Storage.setValue(GLANCE_META_TEXT, getText(slot));
            Storage.setValue(GLANCE_META_TYPE, getType(slot));
        } catch (e) {
            // The image may have been written before the metadata throw. Leaving it behind means
            // a cached glance image attributed to nothing, so drop the pair together.
            Log.warn("[CodeStore] could not cache glance image: " + e.getErrorMessage());
            Storage.deleteValue(GLANCE_IMAGE);
            Storage.deleteValue(GLANCE_META_TEXT);
            Storage.deleteValue(GLANCE_META_TYPE);
        }
    }

    // ------------------------------------------------- generated code cache

    //! Generated codes are cached so a code is built once, not rebuilt on every open.
    //!
    //! This is also what lets the glance show a code at all. The glance has a fraction of the
    //! app's memory and the same watchdog, so it can read and draw a matrix but must never build
    //! one. The app populates this cache; the glance only consumes it.
    function matrixKey(slot as Number) as String { return "qr_matrix_" + slot; }
    function matrixSizeKey(slot as Number) as String { return "qr_matrix_size_" + slot; }
    function matrixRunsKey(slot as Number) as String { return "qr_matrix_runs_" + slot; }
    function matrixRunsTextKey(slot as Number) as String { return "qr_matrix_runs_text_" + slot; }
    function barsKey(slot as Number) as String { return "code_bars_" + slot; }
    function generatedMetaTextKey(slot as Number) as String { return "gen_meta_text_" + slot; }
    function generatedMetaTypeKey(slot as Number) as String { return "gen_meta_type_" + slot; }

    //! True when the cached generated code still matches the slot's text and type.
    function isGeneratedValid(slot as Number) as Boolean {
        var text = getText(slot);
        if (text == null) { return false; }

        var metaText = Storage.getValue(generatedMetaTextKey(slot));
        if (!(metaText instanceof String) || !metaText.equals(text)) { return false; }

        var metaType = Storage.getValue(generatedMetaTypeKey(slot));
        if (!(metaType instanceof String) || !metaType.equals(getType(slot))) { return false; }

        return isBarcode(slot)
            ? Storage.getValue(barsKey(slot)) != null
            : Storage.getValue(matrixKey(slot)) != null && hasRunsItNeeds(slot, text);
    }

    //! A large symbol is only usable with the runs that belong to it. A release that does not
    //! know about runs may have cached the symbol without them, or replaced it and left old ones.
    function hasRunsItNeeds(slot as Number, text as String) as Boolean {
        var side = Storage.getValue(matrixSizeKey(slot));
        if (!(side instanceof Number) || side < QrMatrix.RUNS_FROM_SIZE) { return true; }

        var runsText = Storage.getValue(matrixRunsTextKey(slot));
        return runsText instanceof String && runsText.equals(text);
    }

    function cachedMatrix(slot as Number) as QrMatrix? {
        if (isBarcode(slot) || !isGeneratedValid(slot)) { return null; }
        var modules = Storage.getValue(matrixKey(slot));
        var side = Storage.getValue(matrixSizeKey(slot));
        if (!(modules instanceof ByteArray) || !(side instanceof Number)) { return null; }
        if (modules.size() != side * side) { return null; }

        var matrix = new QrMatrix(side);
        matrix.modules = modules;
        if (side >= QrMatrix.RUNS_FROM_SIZE) {
            var runs = Storage.getValue(matrixRunsKey(slot));
            if (runs instanceof ByteArray) { matrix.runs = runs; }
        }
        return matrix;
    }

    function cachedBars(slot as Number) as ByteArray? {
        if (!isBarcode(slot) || !isGeneratedValid(slot)) { return null; }
        var bars = Storage.getValue(barsKey(slot));
        return bars instanceof ByteArray ? bars : null;
    }

    function putMatrix(slot as Number, matrix as QrMatrix) as Void {
        var text = getText(slot);
        if (text == null) { return; }
        try {
            Storage.setValue(matrixKey(slot), matrix.modules as Application.PropertyValueType);
            Storage.setValue(matrixSizeKey(slot), matrix.size);
            if (matrix.runs != null) {
                Storage.setValue(matrixRunsKey(slot), matrix.runs as Application.PropertyValueType);
                Storage.setValue(matrixRunsTextKey(slot), text);
            } else {
                Storage.deleteValue(matrixRunsKey(slot));
                Storage.deleteValue(matrixRunsTextKey(slot));
            }
            Storage.deleteValue(barsKey(slot));
            stampGeneratedMeta(slot, text);
        } catch (e) {
            Log.warn("[CodeStore] could not cache the generated code: " + e.getErrorMessage());
            clearGenerated(slot);
        }
    }

    function putBars(slot as Number, bars as ByteArray) as Void {
        var text = getText(slot);
        if (text == null) { return; }
        try {
            Storage.setValue(barsKey(slot), bars as Application.PropertyValueType);
            Storage.deleteValue(matrixKey(slot));
            Storage.deleteValue(matrixSizeKey(slot));
            Storage.deleteValue(matrixRunsKey(slot));
            Storage.deleteValue(matrixRunsTextKey(slot));
            stampGeneratedMeta(slot, text);
        } catch (e) {
            Log.warn("[CodeStore] could not cache the generated code: " + e.getErrorMessage());
            clearGenerated(slot);
        }
    }

    function stampGeneratedMeta(slot as Number, text as String) as Void {
        Storage.setValue(generatedMetaTextKey(slot), text);
        Storage.setValue(generatedMetaTypeKey(slot), getType(slot));
    }

    function clearGenerated(slot as Number) as Void {
        Storage.deleteValue(matrixKey(slot));
        Storage.deleteValue(matrixSizeKey(slot));
        Storage.deleteValue(matrixRunsKey(slot));
        Storage.deleteValue(matrixRunsTextKey(slot));
        Storage.deleteValue(barsKey(slot));
        Storage.deleteValue(generatedMetaTextKey(slot));
        Storage.deleteValue(generatedMetaTypeKey(slot));
    }

    // ------------------------------------------------------ settings editor

    function phoneTextKey(slot as Number) as String { return "code" + (slot + 1) + "Text"; }
    function phoneTitleKey(slot as Number) as String { return "code" + (slot + 1) + "Title"; }
    function phoneTypeKey(slot as Number) as String { return "code" + (slot + 1) + "Type"; }

    function property(key as String) as Object? {
        try {
            return Application.Properties.getValue(key) as Object?;
        } catch (e) {
            Log.warn("[CodeStore] could not read " + key + ": " + e.getErrorMessage());
            return null;
        }
    }

    function stringProperty(key as String) as String {
        var value = property(key);
        return value instanceof String ? value : "";
    }

    //! The code text the phone's settings hold for a slot, or "" when that entry is empty.
    function phoneText(slot as Number) as String { return stringProperty(phoneTextKey(slot)); }
    function phoneTitle(slot as Number) as String { return stringProperty(phoneTitleKey(slot)); }
    function phoneType(slot as Number) as String { return normaliseType(property(phoneTypeKey(slot))); }

    function phoneHasCodes() as Boolean {
        for (var slot = 0; slot < PHONE_CODES; slot++) {
            if (phoneText(slot).length() > 0) { return true; }
        }
        return false;
    }

    //! Bring the two stores into agreement at startup.
    //!
    //! The app publishes every change made on the watch as it happens, so any difference left is
    //! something the phone saved while the app was closed, and the phone wins. It is only empty
    //! on a fresh install, and then there is nothing to adopt. The exception is a slot whose
    //! publish failed: the phone's settings are the stale side for that one.
    function reconcile() as Void {
        adoptProperties();
        if (!phoneHasCodes() || pendingPublishes().size() > 0) { publishProperties(); }
        importKeptCodes();
    }

    function pendingPublishes() as Array<Number> {
        var pending = Storage.getValue(PUBLISH_PENDING);
        return pending instanceof Array ? pending as Array<Number> : [] as Array<Number>;
    }

    function setPendingPublishes(slots as Array<Number>) as Void {
        try {
            if (slots.size() == 0) {
                Storage.deleteValue(PUBLISH_PENDING);
            } else {
                Storage.setValue(PUBLISH_PENDING, slots as Application.PropertyValueType);
            }
        } catch (e) {
            Log.warn("[CodeStore] could not record pending publishes: " + e.getErrorMessage());
        }
    }

    //! Copy the phone's settings into Storage. Returns true when anything changed.
    //!
    //! Called when the phone pushes new settings, and at startup. Only slots whose encoded
    //! content actually changed lose their cached code. Slots past `PHONE_CODES` are not the
    //! phone's to change and are left alone.
    //!
    //! An entry emptied on the phone deletes its code, but only while another entry still has
    //! one. All of them empty is also what settings that were never filled in look like, and
    //! wiping every code by mistake is worse than having to delete the last one on the watch.
    function adoptProperties() as Boolean {
        if (!phoneHasCodes()) { return false; }

        var changed = false;
        var pending = pendingPublishes();
        for (var slot = 0; slot < PHONE_CODES; slot++) {
            if (pending.indexOf(slot) >= 0) { continue; }
            // An entry that cannot be read is not an entry that was emptied.
            var text = property(phoneTextKey(slot));
            if (!(text instanceof String)) { continue; }

            var previousText = getText(slot);
            if (text.length() == 0) {
                if (previousText != null) {
                    deleteSlot(slot);
                    changed = true;
                }
                continue;
            }

            var type = phoneType(slot);
            if (previousText == null || !previousText.equals(text) || !getType(slot).equals(type)) {
                changed = true;
            }
            save(slot, phoneTitle(slot), text, type);
        }
        return changed;
    }

    //! Publish the first `PHONE_CODES` slots into the phone's settings, writing only what differs.
    function publishProperties() as Void {
        var stale = [] as Array<Number>;
        for (var slot = 0; slot < PHONE_CODES; slot++) {
            if (!isPublished(slot)) { stale.add(slot); }
        }

        // Recorded before the first write. The app can be stopped between two of them, and the
        // next start would take the half-written entry for an edit made on the phone.
        if (stale.size() > 0) { setPendingPublishes(stale); }

        var failed = [] as Array<Number>;
        for (var i = 0; i < stale.size(); i++) {
            var slot = stale[i];
            var text = getText(slot);
            try {
                publishString(phoneTextKey(slot), text != null ? text : "");
                publishString(phoneTitleKey(slot), text != null ? getTitle(slot) : "");
                Application.Properties.setValue(
                    phoneTypeKey(slot), text != null && isBarcode(slot) ? 1 : 0);
            } catch (e) {
                Log.warn("[CodeStore] could not publish slot " + slot + ": " + e.getErrorMessage());
                failed.add(slot);
            }
        }
        setPendingPublishes(failed);
    }

    function isPublished(slot as Number) as Boolean {
        var text = getText(slot);
        if (text == null) {
            return phoneText(slot).length() == 0 && phoneTitle(slot).length() == 0
                && phoneType(slot).equals(TYPE_QR);
        }
        return phoneText(slot).equals(text) && phoneTitle(slot).equals(getTitle(slot))
            && phoneType(slot).equals(getType(slot));
    }

    function publishString(key as String, value as String) as Void {
        if (!stringProperty(key).equals(value)) { Application.Properties.setValue(key, value); }
    }

    // --------------------------------------------- settings from 0.7.0 and older

    //! Read `codesList` and return only entries that are well formed, in order.
    //! Malformed entries — including the `null` holes written by older releases on delete —
    //! are skipped rather than propagated.
    function readLegacyList() as Array<Dictionary> {
        var raw = property(PROP_CODES);
        if (!(raw instanceof Array)) { return [] as Array<Dictionary>; }

        var entries = [] as Array<Dictionary>;
        for (var i = 0; i < raw.size(); i++) {
            // `Properties.ValueType` (raw's element type) does not include Dictionary, even
            // though a `codesList` entry always is one. Cast to Object? so `instanceof Dictionary`
            // narrows normally instead of being seen as statically impossible, which is what made
            // the 9.x checker flag the rest of this block as unreachable.
            var entry = raw[i] as Object?;
            if (!(entry instanceof Dictionary)) { continue; }
            var text = entry.get(PROP_TEXT);
            if (!(text instanceof String) || text.length() == 0) { continue; }

            var title = entry.get(PROP_TITLE);
            var clean = {};
            clean.put(PROP_TYPE, normaliseType(entry.get(PROP_TYPE)));
            clean.put(PROP_TITLE, title instanceof String ? title : "");
            clean.put(PROP_TEXT, text);
            entries.add(clean);
        }
        return entries;
    }

    //! Make Storage hold exactly what `codesList` does, if it holds anything. Returns the entries
    //! that could not be saved: Storage is full, or there are more of them than slots.
    function adoptLegacyList() as Array<Dictionary> {
        var unsaved = [] as Array<Dictionary>;
        var entries = readLegacyList();
        if (entries.size() == 0) { return unsaved; }

        // Deletions first: they free the space the rest may need.
        for (var slot = entries.size(); slot < MAX_CODES; slot++) {
            if (getText(slot) != null) { deleteSlot(slot); }
        }
        for (var slot = 0; slot < entries.size(); slot++) {
            if (!saveEntry(slot, entries[slot])) { unsaved.add(entries[slot]); }
        }
        return unsaved;
    }

    function saveEntry(slot as Number, entry as Dictionary) as Boolean {
        return save(slot, entry.get(PROP_TITLE) as String, entry.get(PROP_TEXT) as String, entry.get(PROP_TYPE));
    }

    //! Take in codes typed into the new settings before the updated app was first opened, without
    //! losing the codes already in those slots: they move to a free slot. With no room for both,
    //! the code already on the watch stays. Returns the typed codes that did not fit.
    function mergePhoneCodes() as Array<Dictionary> {
        var unsaved = [] as Array<Dictionary>;
        for (var slot = 0; slot < PHONE_CODES; slot++) {
            var text = phoneText(slot);
            if (text.length() == 0) { continue; }

            var type = phoneType(slot);
            var existing = getText(slot);
            var free = -1;
            var saved = true;
            if (existing != null && !(existing.equals(text) && getType(slot).equals(type))) {
                free = nextFreeSlot();
                saved = free >= 0 && save(free, getTitle(slot), existing, getType(slot));
            }
            if (saved && !save(slot, phoneTitle(slot), text, type)) {
                saved = false;
                if (free >= 0) { deleteSlot(free); }
            }
            if (!saved) {
                var entry = {};
                entry.put(PROP_TYPE, type);
                entry.put(PROP_TITLE, phoneTitle(slot));
                entry.put(PROP_TEXT, text);
                unsaved.add(entry);
            }
        }
        return unsaved;
    }

    //! Leave codes the watch had no room for in `codesList`, for `importKeptCodes` to pick up once
    //! there is. An empty list clears it. Nothing on the phone shows this property any more.
    function keepForLater(entries as Array<Dictionary>) as Void {
        try {
            Application.Properties.setValue(PROP_CODES, entries as Application.PropertyValueType);
        } catch (e) {
            Log.warn("[CodeStore] could not update codesList: " + e.getErrorMessage());
        }
    }

    //! Give codes that were kept for later a free slot each, as far as there is room now.
    function importKeptCodes() as Void {
        var entries = readLegacyList();
        if (entries.size() == 0) { return; }

        var left = [] as Array<Dictionary>;
        for (var i = 0; i < entries.size(); i++) {
            var free = nextFreeSlot();
            if (free < 0 || !saveEntry(free, entries[i])) { left.add(entries[i]); }
        }
        if (left.size() == entries.size()) { return; }

        keepForLater(left);
        publishProperties();
    }
}

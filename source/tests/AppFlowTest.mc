import Toybox.Lang;
import Toybox.Test;
import Toybox.Application;
import Toybox.Application.Storage;

//! Whole-app tests: they boot the real `AppView` inside the simulator and drive the real
//! `ImageService` queue, rather than poking modules in isolation.
//!
//! Only the radio itself is replaced (see `FakeImageService`). Everything either side of it —
//! queueing, dispatch order, callback routing, caching, recovery — is the production path.
//! This is where the "it doesn't work" defects lived, so this is where the regression tests are.

//! Booting the app dispatches the code the user is actually looking at before any prefetch.
(:test)
function appBootDispatchesTheVisibleCodeFirst(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    var view = new AppView();

    Test.assertEqualMessage(view.slots.size(), 3, "all three codes are listed");
    Test.assertEqualMessage(view.activeSlot(), 0, "the first code is the visible one");
    Test.assertEqualMessage(service.inFlight, 0, "the visible code is the one being fetched");
    Test.assertMessage(service.isQueued(1), "the other codes are queued behind it");
    Test.assertMessage(service.isQueued(2), "the other codes are queued behind it");
    Test.assertMessage(service.isQueued(service.GLANCE), "the glance image is queued too");
    Test.assertEqualMessage(service.requested.size(), 1, "exactly one request is outstanding");

    logger.debug("boot requested: " + service.requested[0]);
    return true;
}

//! The regression test for the defect behind most "it doesn't work" reports.
//!
//! The old code had a single `isDownloading` flag and no queue, so with three codes only one was
//! ever requested and the rest sat on "Loading image..." forever. Every response must hand off
//! to the next request.
(:test)
function everyCodeDownloadsNotJustTheFirst(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    new AppView();
    var served = service.drain();

    logger.debug("served in order: " + served);
    logger.debug("requested " + service.requested.size() + " urls");

    Test.assertMessage(CodeStore.isCacheValid(0), "code 1 was downloaded and cached");
    Test.assertMessage(CodeStore.isCacheValid(1), "code 2 was downloaded — not dropped behind code 1");
    Test.assertMessage(CodeStore.isCacheValid(2), "code 3 was downloaded — not dropped behind code 1");
    Test.assertMessage(CodeStore.isGlanceCacheValid(), "the glance image was downloaded");
    Test.assertEqualMessage(service.pendingCount(), 0, "nothing is left pending");
    Test.assertEqualMessage(served.size(), 4, "three codes plus the glance image");
    return true;
}

//! Each code is fetched from the endpoint its type selects, with its payload percent-encoded.
//! A barcode requested from the QR endpoint is what issue #9 reported.
(:test)
function eachCodeIsFetchedFromItsOwnEndpoint(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Link", "a b&c", CodeStore.TYPE_QR);
    CodeStore.save(1, "Card", "MEMBER 1", CodeStore.TYPE_BARCODE);
    var service = TestSupport.fakeService();

    new AppView();
    service.drain();

    var qr = service.requested[0];
    var barcode = service.requested[1];
    logger.debug("qr      -> " + qr);
    logger.debug("barcode -> " + barcode);

    Test.assertMessage(qr.find("/qr?") != null, "the QR code used the qr endpoint");
    Test.assertMessage(barcode.find("/barcode?") != null, "the barcode used the barcode endpoint");
    Test.assertMessage(qr.find("a%20b%26c") != null,
        "the space and ampersand were percent-encoded, not passed through: " + qr);
    Test.assertMessage(qr.find("text=a b&c") == null, "the raw payload never reaches the URL");
    return true;
}

//! A response that never arrives must not take the rest of the queue down with it. The watchdog
//! is what makes this true; without it the in-flight flag stayed set for the whole session.
(:test)
function aLostResponseDoesNotStallTheQueue(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    new AppView();
    Test.assertEqualMessage(service.inFlight, 0, "code 1 is in flight");

    // The radio never calls back; the watchdog fires instead.
    service.onTimeout();

    Test.assertMessage(service.inFlight != 0, "the stalled request released the lock");
    Test.assertMessage(service.inFlight != service.NONE, "the next code started immediately");

    service.drain();

    Test.assertMessage(CodeStore.isCacheValid(1), "the codes behind the stalled one still loaded");
    Test.assertMessage(CodeStore.isCacheValid(2), "the codes behind the stalled one still loaded");
    logger.debug("recovered from a lost response; slot 0 requeued for retry");
    return true;
}

//! A response must land on the code it was requested for, even if the list was rebuilt while it
//! was in flight. The old code kept an index into the view's array, so a settings sync mid
//! download wrote the bitmap onto a different code.
(:test)
function aResponseLandsOnTheRightCodeAfterTheListChanges(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    var view = new AppView();
    Test.assertEqualMessage(service.inFlight, 0, "code 1 is in flight");

    // The phone pushes a settings change that removes the first code while the request is out.
    CodeStore.deleteSlot(0);
    view.onCodesChanged();

    Test.assertMessage(service.inFlight != 1 && service.inFlight != 2,
        "rebuilding the list did not repoint the in-flight request at another code");

    service.respondOk();

    Test.assertMessage(!CodeStore.isCacheValid(1),
        "the response for the deleted code did not land on code 2");
    Test.assertMessage(!CodeStore.isCacheValid(2),
        "the response for the deleted code did not land on code 3");
    logger.debug("stale response discarded instead of corrupting another code");
    return true;
}

//! A warm start must not re-fetch anything. The old cache check compared strings with `!=`,
//! which is reference equality in Monkey C and therefore always true, so every launch threw the
//! cache away and re-downloaded every code.
(:test)
function aWarmStartDownloadsNothing(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var first = TestSupport.fakeService();
    new AppView();
    first.drain();

    // Restart: fresh service, fresh view, same storage.
    var restarted = TestSupport.fakeService();
    new AppView();

    Test.assertEqualMessage(restarted.inFlight, restarted.NONE, "nothing was requested on restart");
    Test.assertEqualMessage(restarted.queue.size(), 0, "nothing was queued on restart");
    Test.assertEqualMessage(restarted.requested.size(), 0, "no URL was fetched on restart");
    logger.debug("warm start issued no requests");
    return true;
}

//! Moving to a code with no image yet must put it at the front of the queue, so the user is not
//! waiting on prefetches for codes they cannot see.
(:test)
function movingToACodePrioritisesIt(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    var view = new AppView();
    service.respondOk();  // finish code 1, leaving codes 2, 3 and the glance queued

    view.showNext();
    var visible = view.activeSlot();

    Test.assertMessage(
        service.inFlight == visible || (service.queue.size() > 0 && service.queue[0] == visible),
        "the code the user moved to is being fetched or is next, not stuck behind the glance");
    logger.debug("moved to slot " + visible + ", inFlight=" + service.inFlight
        + " queue=" + service.queue);
    return true;
}

//! Offline, the app shows what it has and holds the rest — it must not drop the work.
(:test)
function goingOfflineHoldsTheQueueInsteadOfLosingIt(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    new AppView();
    service.respondOk();  // code 1 lands before the phone goes away

    Test.assertMessage(service.pendingCount() > 0, "there is still work queued");

    // -104 is what the radio reports when the phone is not reachable.
    service.respondWith(-104);

    Test.assertMessage(service.pendingCount() > 0,
        "work queued while offline is retained, not discarded");
    Test.assertMessage(CodeStore.isCacheValid(0),
        "the code that already downloaded is still displayable offline");
    logger.debug("offline: " + service.pendingCount() + " downloads retained");
    return true;
}

//! Deleting a code and adding a new one reuses the storage slot. The old code left the previous
//! image behind, so the new code briefly displayed the deleted code's QR.
(:test)
function reusingASlotNeverShowsTheOldCode(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    CodeStore.save(0, "Old", "old-payload", CodeStore.TYPE_QR);
    var service = TestSupport.fakeService();

    var view = new AppView();
    service.drain();
    Test.assertMessage(CodeStore.isCacheValid(0), "the first code has an image");

    CodeStore.deleteSlot(0);
    Test.assertEqualMessage(CodeStore.nextFreeSlot(), 0, "the slot is reused");
    CodeStore.save(0, "New", "new-payload", CodeStore.TYPE_QR);

    view.onCodesChanged();

    Test.assertMessage(view.currentImage == null,
        "the new code shows no image until its own one arrives, not the deleted code's");
    Test.assertMessage(!CodeStore.isCacheValid(0), "the stale image was not reused");
    logger.debug("slot reuse starts from a clean cache");
    return true;
}

//! `GlanceView extends WatchUi.GlanceView` shadows its own superclass name, which makes the
//! initializer call look like infinite recursion. It resolves to the superclass, and this test
//! is what keeps that true — a stack overflow here would be a blank glance on a real watch.
(:test)
function glanceViewConstructsWithoutRecursing(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var view = new GlanceView();
    Test.assertMessage(view != null, "the glance view constructed");
    logger.debug("GlanceView constructed without recursing");
    return true;
}

//! With on-device generation on -- the default -- opening a code must not touch the network at
//! all. This is the whole point of generating locally: no service, no proxy, no waiting.
(:test)
function generatedCodesNeverHitTheNetwork(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    var service = TestSupport.fakeService();

    var view = new AppView();

    Test.assertEqualMessage(service.requested.size(), 0, "nothing was requested");
    Test.assertEqualMessage(service.pendingCount(), 0, "nothing was even queued");
    Test.assertEqualMessage(service.inFlight, service.NONE, "no request is in flight");

    // The barcode is generated inline; the QR is handed to the incremental builder.
    view.position = 1;
    view.currentSlot = -1;
    view.loadCurrent();
    Test.assertMessage(view.currentBars != null, "the barcode was generated on the spot");
    Test.assertEqualMessage(service.requested.size(), 0, "still nothing requested");

    logger.debug("on-device generation issued zero requests");
    return true;
}

//! The longest code the settings accept must be cut into slices small enough for the watchdog,
//! and still be done within a few seconds at one slice every 50 ms.
//!
//! The simulator does not run the watchdog in unit tests, so this can only check the slicing.
//! `scripts/watchdog-test.sh` runs the real app under it.
(:test)
function theLongestCodeIsBuiltInManySmallSlices(logger as Test.Logger) as Boolean {
    var text = "https://example.com/";
    while (text.length() < 256) { text += "a"; }

    var builder = new QrBuilder(text);
    var slices = 1;
    while (slices < 200 && !builder.advance()) { slices++; }
    logger.debug("256 characters took " + slices + " slices");

    Test.assertMessage(!builder.failed && builder.matrix != null, "the builder finished");
    Test.assertEqualMessage(builder.matrix.size, 65, "version 12 for this payload");
    // The runs it is drawn from must cover exactly the dark modules, also after being stored.
    TestSupport.reset();
    CodeStore.save(0, "Long", text, CodeStore.TYPE_QR);
    CodeStore.putMatrix(0, builder.matrix as QrMatrix);
    var cached = CodeStore.cachedMatrix(0);
    Test.assertMessage(cached != null && cached.runs != null, "a large symbol is cached with its runs");
    var redrawn = new QrMatrix(65);
    var runs = cached.runs as ByteArray;
    for (var i = 0; i < runs.size(); i += 3) {
        for (var x = 0; x < runs[i + 2]; x++) { redrawn.set(runs[i + 1] + x, runs[i], 1); }
    }
    Test.assertMessage(redrawn.modules.equals(cached.modules), "the runs redraw the same symbol");

    // A release without runs may have replaced the symbol and left these runs behind.
    Storage.setValue(CodeStore.matrixRunsTextKey(0), "something else");
    Test.assertMessage(CodeStore.cachedMatrix(0) == null, "runs of another code are not drawn");

    Test.assertMessage(slices > 50, "the work was spread out, got " + slices + " slices");
    Test.assertMessage(slices < 120, "but not over more than six seconds, got " + slices + " slices");
    return true;
}

//! Opening the menu hides the code screen, which stops the timer that builds the code. Coming
//! back has to start it again, or the screen says "Generating code..." until the app is restarted.
(:test)
function comingBackFromTheMenuFinishesTheCode(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Pass", "https://example.com/pass?id=42&type=member", CodeStore.TYPE_QR);
    TestSupport.fakeService();

    var view = new AppView();
    Test.assertMessage(view.generating, "generation starts with the view");
    view.onHide();
    Test.assertMessage(!view.generating, "the menu pauses it");
    view.onShow();
    Test.assertMessage(view.generating, "and coming back resumes it");

    for (var i = 0; i < 100 && view.generating; i++) { view.onGenerateTick(); }
    Test.assertMessage(view.currentMatrix != null, "the code is finished");
    view.onShow();
    Test.assertMessage(!view.generating, "nothing is left to resume");
    return true;
}

//! The code can change while the menu has paused its build. What was being built must not end up
//! on screen, or in the cache, as the new code.
(:test)
function aPausedBuildOfAnEditedCodeIsDropped(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Pass", "https://example.com/pass?id=42&type=member", CodeStore.TYPE_QR);
    TestSupport.fakeService();
    var view = new AppView();
    view.onHide();

    CodeStore.save(0, "Pass", "B", CodeStore.TYPE_QR);
    view.onShow();
    for (var i = 0; i < 200 && view.generating; i++) { view.onGenerateTick(); }
    var matrix = CodeStore.cachedMatrix(0);
    Test.assertMessage(matrix != null, "the new code was built");
    Test.assertEqualMessage(matrix.size, 21, "and it is the short one");

    CodeStore.save(0, "Pass", "https://example.com/pass?id=42&type=member", CodeStore.TYPE_QR);
    view.onCodesChanged();
    view.onHide();
    Application.Properties.setValue(CodeGeneration.SETTING, false);
    view.onCodesChanged();
    view.onShow();
    Test.assertMessage(!view.generating, "nothing resumes once generation is off");
    return true;
}

//! A QR is built across timer slices, so the builder must reach a finished matrix.
(:test)
function theIncrementalBuilderFinishesAQrCode(logger as Test.Logger) as Boolean {
    var builder = new QrBuilder("https://example.com/pass?id=42&type=member");
    var steps = 0;
    // Check the bound before advancing, or the loop takes one slice more than it claims.
    while (steps < 50 && !builder.advance()) { steps++; }

    Test.assertMessage(!builder.failed, "the builder did not fail");
    Test.assertMessage(builder.matrix != null, "a matrix was produced");
    Test.assertEqualMessage(builder.matrix.size, 29, "version 3 for this payload");

    // The symbol itself is checked against the reference in QrTest, through this same builder.
    logger.debug("builder finished in " + steps + " slices");
    return true;
}

// ---------------------------------------------------------------- on-watch feedback
// Three things reported from a real fenix 8, each pinned here.

//! "When adding a code it says SYNCING. Where to?"
//!
//! Saving a code queued a download even though the code is generated locally, so the banner
//! claimed to be syncing and the request then failed with the proxy's 404.
(:test)
function addingACodeDoesNotStartADownload(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    var service = TestSupport.fakeService();

    var menu = new AddCodeMenu(new AppView());
    menu.codeTitle = "Gym";
    menu.codeText = "MEMBER 12345";
    menu.codeType = CodeStore.TYPE_BARCODE;
    menu.save();

    Test.assertEqualMessage(CodeStore.count(), 1, "the code was saved");
    Test.assertEqualMessage(service.requested.size(), 0, "saving requested nothing");
    Test.assertEqualMessage(service.pendingCount(), 0, "and queued nothing, so no SYNCING banner");
    logger.debug("saving a code stays entirely local");
    return true;
}

//! Selecting Type / Title / Text in the code menu used to just close the menu. It now opens an
//! editor over the same slot, so saving rewrites that code instead of adding a second one.
(:test)
function editingACodeRewritesItsSlot(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    TestSupport.fakeService();
    CodeStore.save(0, "Gym", "MEMBER 12345", CodeStore.TYPE_QR);

    var menu = new AddCodeMenu(new AppView());
    menu.edit(0);
    Test.assertEqualMessage(menu.codeTitle, "Gym", "the editor starts from the stored title");
    Test.assertEqualMessage(menu.codeText, "MEMBER 12345", "and the stored text");
    Test.assertEqualMessage(menu.codeType, CodeStore.TYPE_QR, "and the stored type");

    menu.codeText = "MEMBER 99999";
    menu.codeType = CodeStore.TYPE_BARCODE;
    menu.save();

    Test.assertEqualMessage(CodeStore.count(), 1, "editing did not add a second code");
    Test.assertEqualMessage(CodeStore.getText(0), "MEMBER 99999", "the text changed in place");
    Test.assertEqualMessage(CodeStore.getType(0), CodeStore.TYPE_BARCODE, "and so did the type");
    logger.debug("edit saves back into the same slot");
    return true;
}

//! A phone settings sync can replace the code while the editor is open. Saving the stale draft
//! would silently overwrite that change, so the editor refuses.
(:test)
function editingRefusesToOverwriteACodeChangedMeanwhile(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    TestSupport.fakeService();
    CodeStore.save(0, "Gym", "MEMBER 12345", CodeStore.TYPE_QR);

    var menu = new AddCodeMenu(new AppView());
    menu.edit(0);
    CodeStore.save(0, "Gym", "CHANGED ON PHONE", CodeStore.TYPE_QR);

    menu.codeTitle = "Gym 2";
    menu.save();

    Test.assertEqualMessage(CodeStore.getText(0), "CHANGED ON PHONE", "the newer code survived");
    Test.assertEqualMessage(CodeStore.getTitle(0), "Gym", "and so did its title");
    logger.debug("a stale edit does not overwrite the slot");
    return true;
}

//! Same race for a full-size image: the code is edited while its download is out. The response is
//! for the old text, so it must not be cached under the new one, and the new text must be fetched.
(:test)
function aFullSizeResponseForAnEditedCodeIsNotCached(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, false);
    var service = TestSupport.fakeService();
    CodeStore.save(0, "Gym", "OLD TEXT", CodeStore.TYPE_QR);

    service.enqueueFirst(0);
    service.pump();
    Test.assertEqualMessage(service.inFlight, 0, "slot 0 is downloading");

    var menu = new AddCodeMenu(new AppView());
    menu.edit(0);
    menu.codeText = "NEW TEXT";
    menu.save();

    service.respondOk();
    Test.assertMessage(!CodeStore.isCacheValid(0), "the old text's image was not cached as the new text's");
    Test.assertEqualMessage(service.inFlight, 0, "the edited code is requested");

    service.respondOk();
    Test.assertMessage(CodeStore.isCacheValid(0), "the refetched image is cached");
    return true;
}

//! A title-only edit does not change the image, so a response that arrives meanwhile is still good.
(:test)
function aTitleOnlyEditKeepsTheInFlightImage(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, false);
    var service = TestSupport.fakeService();
    CodeStore.save(0, "Gym", "SAME TEXT", CodeStore.TYPE_QR);

    service.enqueueFirst(0);
    service.pump();
    CodeStore.save(0, "Gym renamed", "SAME TEXT", CodeStore.TYPE_QR);
    service.respondOk();

    Test.assertMessage(CodeStore.isCacheValid(0), "cached: nothing the image shows changed");
    Test.assertEqualMessage(service.requested.size(), 1, "and no second request");
    return true;
}

//! A slot the service gave up on is skipped by the queue. Editing it to different content must
//! lift that, or the edited code would never be requested.
(:test)
function editingAPermanentlyFailedCodeRetriesIt(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, false);
    var service = TestSupport.fakeService();
    CodeStore.save(0, "Gym", "OLD TEXT", CodeStore.TYPE_QR);

    service.enqueueFirst(0);
    service.pump();
    service.respondWith(400);
    Test.assertMessage(service.isPermanentlyFailed(0), "the service gave up on the old text");

    var menu = new AddCodeMenu(new AppView());
    menu.edit(0);
    menu.codeText = "NEW TEXT";
    menu.save();

    Test.assertMessage(!service.isPermanentlyFailed(0), "the failure record was cleared");
    // Queued, not necessarily in flight: a glance request may already be out ahead of it.
    Test.assertMessage(service.isQueued(0) || service.inFlight == 0, "and the edited code is queued for download");
    return true;
}

//! Driven through the real on-device "Add Code" entry point rather than calling `CodeStore`
//! directly: a code added on the watch has to be there the next time the phone's settings open,
//! and still be on the watch after the restart that reads those settings back.
(:test)
function addingACodeOnTheWatchReachesThePhone(logger as Test.Logger) as Boolean {
    TestSupport.reset();

    var menu = new AddCodeMenu(new AppView());
    menu.codeTitle = "Gym";
    menu.codeText = "MEMBER 12345";
    menu.codeType = CodeStore.TYPE_BARCODE;
    menu.save();

    TestSupport.assertStringEquals(CodeStore.phoneText(0), "MEMBER 12345", "text");
    TestSupport.assertStringEquals(CodeStore.phoneTitle(0), "Gym", "title");
    TestSupport.assertStringEquals(CodeStore.phoneType(0), CodeStore.TYPE_BARCODE, "type");

    CodeStore.reconcile();
    Test.assertEqualMessage(CodeStore.count(), 1, "the code survives a restart");
    return true;
}

//! "I go to the glance and see 'failed to load code' / 'open to load code'."
//!
//! The glance only ever read downloaded images, so with generation on it had nothing to show and
//! fell through to an error. It now draws what the app cached.
(:test)
function theGlanceDrawsGeneratedCodes(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Gym card", "MEMBER 12345", CodeStore.TYPE_BARCODE);

    Test.assertMessage(CodeStore.cachedBars(0) == null, "nothing cached before the app runs");

    TestSupport.fakeService();
    new AppView();   // opening the code generates and caches it

    Test.assertMessage(CodeStore.cachedBars(0) != null,
        "the app cached the generated barcode for the glance to draw");
    Test.assertMessage(CodeStore.isGeneratedValid(0), "and the cache is valid for this slot");
    logger.debug("glance has a generated code to draw without any download");
    return true;
}

//! "There is an intermediate screen that shouldn't be there."
//!
//! A QR is built across timer slices, so the first open shows a brief 'generating' state. Once
//! cached it must be drawn on the very first frame, with no intermediate state at all.
(:test)
function aCachedCodeIsDrawnOnTheFirstFrame(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Pass", "https://example.com/pass?id=42&type=member", CodeStore.TYPE_QR);

    // Generate it the way the app does, then cache it.
    var builder = new QrBuilder("https://example.com/pass?id=42&type=member");
    for (var i = 0; i < 50 && !builder.advance(); i++) {}
    CodeStore.putMatrix(0, builder.matrix as QrMatrix);

    TestSupport.fakeService();
    var view = new AppView();

    Test.assertMessage(view.currentMatrix != null,
        "the cached matrix is loaded immediately, not built again");
    Test.assertMessage(view.hasSomethingToDraw(), "so the first frame has a code to draw");
    Test.assertEqualMessage(view.currentMatrix.size, 29, "and it is the right symbol");
    logger.debug("a cached code needs no intermediate screen");
    return true;
}

//! Changing a code must invalidate what was generated from the old text, or the watch would show
//! the previous code.
(:test)
function editingACodeDropsTheGeneratedCache(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "One", "FIRST", CodeStore.TYPE_BARCODE);

    TestSupport.fakeService();
    new AppView();
    Test.assertMessage(CodeStore.cachedBars(0) != null, "precondition: generated and cached");

    CodeStore.save(0, "One", "SECOND", CodeStore.TYPE_BARCODE);
    Test.assertMessage(CodeStore.cachedBars(0) == null, "the old barcode was dropped");
    Test.assertMessage(!CodeStore.isGeneratedValid(0), "and the cache reads as stale");
    logger.debug("editing a code invalidates what was generated from it");
    return true;
}

//! "I leave the glance, go back, and it says 'open to load code' again."
//!
//! The glance can only draw what is already cached, and only the visible code was ever built.
//! Opening the app must also prepare the code the glance shows, even when that is a different
//! slot from the one on screen.
(:test)
function openingTheAppPreparesTheGlanceCode(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Gym card", "MEMBER 12345", CodeStore.TYPE_BARCODE);
    CodeStore.save(1, "Second", "ANOTHER", CodeStore.TYPE_BARCODE);
    TestSupport.fakeService();

    var view = new AppView();
    view.showNext();          // look at slot 1, not the one the glance draws
    Test.assertEqualMessage(view.activeSlot(), 1, "the second code is on screen");

    Test.assertMessage(CodeStore.isGeneratedValid(0),
        "the glance's code (slot 0) was prepared even though slot 1 is on screen");
    Test.assertMessage(CodeStore.cachedBars(0) != null, "and the glance can read it back");
    logger.debug("glance code prepared regardless of which code is on screen");
    return true;
}

//! Opening the app must not switch the backlight off.
//!
//! `applyScreenTimeout` runs on every show, and with "keep screen on" off it called
//! `Backlight.disable()`. That did not just release a hold, it drove `Attention.backlight(false)`
//! and blacked out the display as soon as the app opened.
(:test)
function openingTheAppDoesNotDarkenTheScreen(logger as Test.Logger) as Boolean {
    var backlight = new Backlight();

    // Never enabled, so there is no hold to release and nothing to switch off.
    backlight.disable();
    Test.assertMessage(!backlight.isHolding(), "not holding the backlight after a bare disable");

    // A hold that was actually taken is still released.
    backlight.enable();
    if (Backlight.isSupported()) {
        Test.assertMessage(backlight.isHolding(), "enable() takes the hold");
    }
    backlight.disable();
    Test.assertMessage(!backlight.isHolding(), "disable() releases it again");
    logger.debug("backlight is only switched off when it was switched on");
    return true;
}

//! Pressing Select to open the in-app menu must not darken the screen either.
//!
//! `onHide()` released the backlight hold unconditionally on every hide, and `disable()` drives
//! `Attention.backlight(false)` when a hold was taken. Select pushes the code menu, which hides
//! `AppView` -- so with "keep screen on" on, opening the menu blacked out the display immediately,
//! even though the user never left the app.
(:test)
function openingTheMenuDoesNotDarkenTheScreen(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var app = Application.getApp() as App;
    app.backlight = new Backlight();
    app.backlight.enable();

    if (!Backlight.isSupported()) {
        logger.debug("Attention.backlight not supported here; nothing to assert");
        return true;
    }
    Test.assertMessage(app.backlight.isHolding(), "precondition: the hold is taken");

    var view = new AppView();
    view.onHide();

    Test.assertMessage(app.backlight.isHolding(),
        "the hold must survive navigating away from the code screen within the app");

    app.backlight.disable();
    logger.debug("backlight hold survives onHide (e.g. opening the menu)");
    return true;
}

//! The user's choice of screen behaviour is honoured in both directions.
//!
//! The shipped default is `true`, set on the `keepScreenOn` property in
//! resources/drawables/properties.xml -- a code that dims while you hold your wrist up to a
//! scanner is not much use. That default cannot be asserted here: the simulator persists
//! properties between runs, so "nothing stored yet" is not a reachable state in a test.
(:test)
function theScreenSettingIsHonoured(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    var app = Application.getApp();

    Application.Properties.setValue("keepScreenOn", false);
    app.loadSettings();
    Test.assertMessage(!app.keepScreenOn, "an explicit off is honoured");

    Application.Properties.setValue("keepScreenOn", true);
    app.loadSettings();
    Test.assertMessage(app.keepScreenOn, "and an explicit on");
    logger.debug("screen-on setting round-trips in both directions");
    return true;
}

//! While the watch is building a code it must not claim to be loading one.
//!
//! Nothing is fetched when codes are generated on the device, so "Loading code..." described
//! work that was not happening. The download wording still applies when the service is the
//! source.
(:test)
function theWaitMessageSaysWhatIsActuallyHappening(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Pass", "https://example.com/pass?id=42&type=member", CodeStore.TYPE_QR);
    TestSupport.fakeService();

    var view = new AppView();
    Test.assertEqualMessage(view.placeholderMessage(), "Generating code...",
        "the watch says it is generating, not loading");

    // With generation off the service is the source again, and so is its wording.
    Application.Properties.setValue(CodeGeneration.SETTING, false);
    Test.assertEqualMessage(view.placeholderMessage(), "Loading code...",
        "the download path still says loading");
    logger.debug("wait message matches where the code is coming from");
    return true;
}

//! "Code 1 of 1" tells the user nothing, so a lone code gets no counter -- but the moment there
//! is more than one, the position is worth stating again.
(:test)
function aLoneCodeGetsNoCounter(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Application.Properties.setValue(CodeGeneration.SETTING, true);
    CodeStore.save(0, "Club card", "FFCC12345", CodeStore.TYPE_BARCODE);

    var view = new AppView();
    Test.assertEqualMessage(view.slots.size(), 1, "precondition: exactly one code");
    Test.assertMessage(!view.showsCounter(), "a single code needs no 'Code 1 of 1'");

    CodeStore.save(1, "Loyalty", "MEMBER 12345", CodeStore.TYPE_BARCODE);
    view.onCodesChanged();
    Test.assertEqualMessage(view.slots.size(), 2, "precondition: a second code was added");
    Test.assertMessage(view.showsCounter(), "with two codes the counter comes back");

    logger.debug("counter is drawn only when there is something to count");
    return true;
}

// ------------------------------------------------------------- review findings

//! A long barcode must never be laid out wider than the space it has.
//!
//! The quiet zone was charged at full width before the fit was checked, so a long payload was
//! pushed off both edges: the start and stop patterns fell outside the screen, and a clipped
//! Code 128 symbol does not scan. The bars are fitted first now, and a payload that genuinely
//! cannot be drawn is reported rather than drawn wrong.
(:test)
function aLongBarcodeIsNeverLaidOutWiderThanTheScreen(logger as Test.Logger) as Boolean {
    // Letters stay in Code B at 11 modules each, so this does not compress the way digits do:
    // 18 characters is 11 * 20 + 13 = 233 modules. A 260px screen offers about 244px, and the
    // old code added a 20-module quiet zone on top of the bars before checking the fit -- 253px,
    // pushing the start and stop patterns off the edges.
    var long = Code128.encode("ABCDEFGHIJKLMNOPQR");
    Test.assertMessage(long != null, "the payload encodes");
    var moduleCount = (long as ByteArray).size();

    var available = (260 * 0.94).toNumber();
    Test.assertMessage(moduleCount + 20 > available,
        "precondition: this payload plus a full quiet zone overflows (" + moduleCount + " + 20 > "
        + available + ")");

    var layout = CodeRenderer.barcodeLayout(moduleCount, available, false);
    Test.assertMessage(layout != null, "it still fits once the quiet zone gives way to the bars");
    Test.assertMessage(layout[2] <= available,
        "total width " + layout[2] + " must fit within " + available);
    logger.debug(moduleCount + " modules in " + available + "px -> width " + layout[2]
        + " (was " + (moduleCount + 20) + ", off-screen)");
    return true;
}

//! A normal payload still gets its full quiet zone.
(:test)
function aShortBarcodeKeepsItsQuietZone(logger as Test.Logger) as Boolean {
    var bars = Code128.encode("MEMBER 12345");
    var available = 244;
    var layout = CodeRenderer.barcodeLayout((bars as ByteArray).size(), available, false);

    Test.assertMessage(layout != null, "a normal payload lays out");
    Test.assertMessage(layout[2] <= available, "and fits: " + layout[2] + " <= " + available);
    Test.assertMessage(layout[1] > 0, "with a quiet zone either side");
    logger.debug("short barcode: scale " + layout[0] + ", quiet " + layout[1] + ", width " + layout[2]);
    return true;
}

//! A payload with no room at all is reported rather than drawn clipped.
(:test)
function anImpossibleBarcodeIsReported(logger as Test.Logger) as Boolean {
    var bars = Code128.encode("ABCDEFGHIJ1234567890");
    // Far less width than the payload has modules: not drawable at one pixel per bar.
    var layout = CodeRenderer.barcodeLayout((bars as ByteArray).size(), 100, false);

    Test.assertMessage(layout == null, "a payload that cannot fit is reported, not clipped");
    logger.debug("unrenderable payload reported instead of drawn off-screen");
    return true;
}

//! `WideBarcode.enabled()` reflects whatever is in Properties, off by default.
(:test)
function wideBarcodeReflectsTheProperty(logger as Test.Logger) as Boolean {
    TestSupport.reset();
    Test.assertMessage(!WideBarcode.enabled(), "off by default after reset");

    Application.Properties.setValue(WideBarcode.SETTING, true);
    Test.assertMessage(WideBarcode.enabled(), "reflects a true property");

    Application.Properties.setValue(WideBarcode.SETTING, false);
    Test.assertMessage(!WideBarcode.enabled(), "reflects a false property");

    logger.debug("WideBarcode.enabled() tracks the wideBarcode property, off by default");
    return true;
}

//! Wide mode trades quiet zone for scale when the default is too conservative to use it -- the
//! exact case from issue #35: a barcode readable on a plastic card but too thin on the watch.
(:test)
function wideModePicksABiggerScaleThanDefault(logger as Test.Logger) as Boolean {
    var bars = Code128.encode("FFCC12345");
    Test.assertMessage(bars != null, "the payload encodes");
    var moduleCount = (bars as ByteArray).size();

    // The fenix843mm from the issue: a 416px round display, 94% given to the barcode box
    // normally, 99% in wide mode (see AppView.drawGeneratedCode / GlanceView.drawGeneratedBarcode).
    var normalAvailable = (416 * 0.94).toNumber();
    var wideAvailable = (416 * 0.99).toNumber();

    var normal = CodeRenderer.barcodeLayout(moduleCount, normalAvailable, false);
    var wide = CodeRenderer.barcodeLayout(moduleCount, wideAvailable, true);

    Test.assertMessage(normal != null, "the default layout fits");
    Test.assertMessage(wide != null, "the wide layout fits");
    Test.assertMessage(wide[0] > normal[0],
        "wide mode should pick a bigger scale: " + wide[0] + " vs default " + normal[0]);
    Test.assertMessage(wide[2] <= wideAvailable,
        "the wide layout must still fit: " + wide[2] + " <= " + wideAvailable);
    Test.assertMessage(wide[1] > 0, "wide mode still keeps some quiet zone, however thin");

    logger.debug(moduleCount + " modules: default scale " + normal[0] + " (" + normal[2]
        + "px), wide scale " + wide[0] + " (" + wide[2] + "px)");
    return true;
}

//! A cancelled request must not write its image into whatever slot took its place.
//!
//! `makeImageRequest` cannot be cancelled. Releasing the in-flight slot on `forget` let the next
//! request start, and the late response -- which reads its target slot at callback time -- was
//! then cached against the wrong code.
(:test)
function aCancelledRequestCannotLandOnAnotherSlot(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    service.enqueueFirst(0);
    service.pump();
    Test.assertEqualMessage(service.inFlight, 0, "slot 0 is in flight");

    service.forget(0);
    Test.assertEqualMessage(service.inFlight, 0,
        "the slot is held until the live request resolves, so nothing else can claim it");
    Test.assertMessage(service.discardInFlight, "and its result is marked for discard");

    // The late response arrives; it must be dropped, not cached anywhere.
    service.onResponse(200, TestSupport.sampleBitmap());
    Test.assertMessage(!CodeStore.isCacheValid(0), "the cancelled slot was not cached");
    Test.assertMessage(!CodeStore.isCacheValid(1), "and it did not land on another slot");
    Test.assertMessage(!service.discardInFlight, "the discard flag is cleared afterwards");
    logger.debug("a cancelled response is dropped rather than misattributed");
    return true;
}

//! The glance shows the first code of the list, and changing the sort changes which code that is.
//! A glance request already in flight is for the old first code; its image must not be cached as
//! the new one's, or the glance would draw one code's image under another code's title.
(:test)
function aGlanceResponseForAnOutdatedFirstCodeIsNotCached(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    CodeStore.save(0, "Zulu", "code-one", CodeStore.TYPE_QR);
    var service = TestSupport.fakeService();

    service.enqueueGlance();
    service.pump();
    Test.assertEqualMessage(service.inFlight, service.GLANCE, "the glance request is in flight");
    Test.assertEqualMessage(CodeStore.firstSlot(), 0, "for the first code under Date added");

    Application.Properties.setValue(SortOrder.SETTING, SortOrder.TITLE);
    Test.assertEqualMessage(CodeStore.firstSlot(), 1, "sorting by title makes another code first");

    service.respondOk();
    Test.assertMessage(!CodeStore.isGlanceCacheValid(), "the stale image was not cached as the new first code's");
    Test.assertEqualMessage(service.inFlight, service.GLANCE, "the glance is requested again for the current first code");

    service.respondOk();
    Test.assertMessage(CodeStore.isGlanceCacheValid(), "the refetched image is cached");
    Test.assertEqualMessage(service.requested.size(), 2, "one request for each first code");
    return true;
}

//! The ordinary case must still cache: nothing changed while the request was out.
(:test)
function aGlanceResponseForTheCurrentFirstCodeIsCached(logger as Test.Logger) as Boolean {
    TestSupport.threeCodes();
    var service = TestSupport.fakeService();

    service.enqueueGlance();
    service.pump();
    service.respondOk();
    Test.assertMessage(CodeStore.isGlanceCacheValid(), "cached when the first code is unchanged");
    Test.assertMessage(!service.isQueued(service.GLANCE), "and not requeued");
    return true;
}

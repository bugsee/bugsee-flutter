package com.bugsee.flutter;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import com.bugsee.library.contracts.common.Callback1;
import com.bugsee.library.contracts.exchange.Breadcrumb;
import com.bugsee.library.contracts.exchange.EventFilter;

import org.junit.Before;
import org.junit.Test;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The properties the breadcrumb filter protects: the SDK's callback runs exactly once per crumb and
 * never with the ORIGINAL crumb after a failure (fail closed), and nothing here waits.
 */
public class BreadcrumbFilterPipelineTest {

    /** A crumb that behaves like the SDK's pooled entry. */
    private static final class FakeCrumb implements Breadcrumb {
        String category = "http";
        Level level = Level.INFO;
        String message = "GET https://x.test/?token=abc";
        String type = "default";
        Map<String, Object> data;
        /** A crumb whose setters do not stick. */
        boolean frozen;

        @Override public long getTimestamp() { return 1L; }
        @Override public void setTimestamp(final long timestamp) { }
        @Override public String getCategory() { return category; }
        @Override public void setCategory(final String value) { if (!frozen) category = value; }
        @Override public Level getLevel() { return level; }
        @Override public void setLevel(final Level value) { if (!frozen) level = value; }
        @Override public String getMessage() { return message; }
        @Override public void setMessage(final String value) { if (!frozen) message = value; }
        @Override public String getType() { return type; }
        @Override public void setType(final String value) { if (!frozen) type = value; }
        @Override public Map<String, Object> getData() { return data; }
        @Override public void setData(final Map<String, Object> value) { if (!frozen) data = value; }
        @Override public void setData(final String key, final Object value) { }
    }

    private static final class Recorder implements Callback1<Breadcrumb> {
        final List<Breadcrumb> calls = new ArrayList<>();
        boolean throwing;

        @Override
        public void run(final Breadcrumb value) {
            calls.add(value);
            if (throwing) {
                throw new IllegalStateException("sdk");
            }
        }
    }

    private static final class Timer implements ReportHandlerPipeline.Cancellable {
        final Runnable task;
        final long delayMs;
        boolean cancelled;

        Timer(final Runnable task, final long delayMs) {
            this.task = task;
            this.delayMs = delayMs;
        }

        @Override
        public void cancel() {
            cancelled = true;
        }
    }

    private final List<Timer> timers = new ArrayList<>();
    private final List<Runnable> posted = new ArrayList<>();
    private final List<BreadcrumbFilterPipeline.Request> delivered = new ArrayList<>();
    private final List<Runnable> unreachables = new ArrayList<>();
    private final List<Object> installs = new ArrayList<>();
    private long now;
    private boolean postRefused;
    private boolean scheduleThrows;
    private boolean installThrows;
    private boolean sinkThrows;
    private BreadcrumbFilterPipeline pipeline;
    private final Object owner = new Object();

    @Before
    public void setUp() {
        pipeline = new BreadcrumbFilterPipeline(
                (task, delayMs) -> {
                    if (scheduleThrows) {
                        throw new IllegalStateException("scheduler");
                    }
                    final Timer timer = new Timer(task, delayMs);
                    timers.add(timer);
                    return timer;
                },
                task -> {
                    if (postRefused) {
                        return false;
                    }
                    posted.add(task);
                    return true;
                },
                () -> now,
                filter -> {
                    if (installThrows) {
                        throw new IllegalStateException("sdk not ready");
                    }
                    installs.add(filter == null ? "removed" : filter);
                });
        pipeline.attach(owner, (request, unreachable) -> {
            if (sinkThrows) {
                throw new IllegalStateException("channel");
            }
            delivered.add(request);
            unreachables.add(unreachable);
        });
    }

    private void runPosted() {
        for (final Runnable task : new ArrayList<>(posted)) {
            task.run();
        }
        posted.clear();
    }

    private static BreadcrumbFilterPipeline.Crumb crumb(final String message) {
        return new BreadcrumbFilterPipeline.Crumb("http", "info", message, "default", null);
    }

    @Test
    public void noFilterSetDropsAtOnce() {
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);
        assertTrue(posted.isEmpty());
    }

    @Test
    public void enablingInstallsTheSdkFilterOnceAndDisablingRemovesIt() {
        pipeline.setEnabled(owner, true);
        pipeline.setEnabled(owner, true);
        assertEquals(1, installs.size());
        assertTrue(pipeline.isInstalled());
        pipeline.setEnabled(owner, false);
        assertEquals(2, installs.size());
        assertEquals("removed", installs.get(1));
        assertFalse(pipeline.isInstalled());
    }

    @Test
    public void anSdkThatRefusesLeavesNothingChanged() {
        installThrows = true;
        try {
            pipeline.setEnabled(owner, true);
            fail();
        } catch (final IllegalStateException expected) {
            // The plugin turns it into an error reply.
        }
        assertFalse(pipeline.isInstalled());
        installThrows = false;
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        assertEquals(1, recorder.calls.size());
        assertNull(recorder.calls.get(0));
    }

    @Test
    public void anEditedAnswerIsWrittenOntoTheSameCrumbAndRunsOnce() {
        pipeline.setEnabled(owner, true);
        final FakeCrumb original = new FakeCrumb();
        final Recorder recorder = new Recorder();
        pipeline.ask(original, recorder);
        assertTrue("no wait: nothing answered yet", recorder.calls.isEmpty());
        runPosted();
        assertEquals(1, delivered.size());
        assertEquals("GET https://x.test/?token=abc", delivered.get(0).crumb.message);
        assertEquals("info", delivered.get(0).crumb.level);
        assertEquals(BreadcrumbFilterPipeline.DEADLINE_MS, timers.get(0).delayMs);

        final Map<String, Object> data = new LinkedHashMap<>();
        data.put("n", 1L);
        assertTrue(pipeline.answer(delivered.get(0).id, new BreadcrumbFilterPipeline.Crumb(
                "http", "warning", "GET https://x.test/", "default", data)));
        assertEquals(1, recorder.calls.size());
        assertSame(original, recorder.calls.get(0));
        assertEquals("GET https://x.test/", original.message);
        assertEquals(Breadcrumb.Level.WARNING, original.level);
        assertEquals(data, original.data);
        assertTrue(timers.get(0).cancelled);

        // A second answer finds nothing.
        assertFalse(pipeline.answer(delivered.get(0).id, null));
        assertEquals(1, recorder.calls.size());
    }

    @Test
    public void aNullAnswerDrops() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        assertTrue(pipeline.answer(delivered.get(0).id, null));
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void theDeadlineDropsTheCrumbAndALateAnswerIsRefused() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        final FakeCrumb original = new FakeCrumb();
        pipeline.ask(original, recorder);
        runPosted();
        timers.get(0).task.run();
        assertEquals(Collections.singletonList(null), recorder.calls);
        assertFalse(pipeline.answer(delivered.get(0).id, crumb("late")));
        assertEquals(1, recorder.calls.size());
        assertEquals("GET https://x.test/?token=abc", original.message);
    }

    @Test
    public void anAnswerThatArrivesPastTheDeadlineBeforeTheTimerRanDrops() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        now += BreadcrumbFilterPipeline.DEADLINE_MS;
        assertTrue(pipeline.answer(delivered.get(0).id, crumb("late")));
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void anUnreachableDartDrops() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        unreachables.get(0).run();
        unreachables.get(0).run();
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void aRefusedPostASchedulerErrorAndASinkErrorAllDrop() {
        pipeline.setEnabled(owner, true);
        Recorder recorder = new Recorder();
        postRefused = true;
        pipeline.ask(new FakeCrumb(), recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);
        postRefused = false;

        recorder = new Recorder();
        scheduleThrows = true;
        pipeline.ask(new FakeCrumb(), recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);
        scheduleThrows = false;

        recorder = new Recorder();
        sinkThrows = true;
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void aThrowingSdkCallbackIsContained() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        recorder.throwing = true;
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        assertTrue(pipeline.answer(delivered.get(0).id, crumb("x")));
        assertEquals(1, recorder.calls.size());
    }

    @Test
    public void anInvalidOrUnstickyAnswerDropsNeverTheOriginal() {
        pipeline.setEnabled(owner, true);

        Recorder recorder = new Recorder();
        FakeCrumb original = new FakeCrumb();
        pipeline.ask(original, recorder);
        runPosted();
        assertTrue(pipeline.answer(delivered.get(0).id, new BreadcrumbFilterPipeline.Crumb(
                "http", "loud", "m", "default", null)));
        assertEquals(Collections.singletonList(null), recorder.calls);

        recorder = new Recorder();
        original = new FakeCrumb();
        original.frozen = true;
        pipeline.ask(original, recorder);
        runPosted();
        assertTrue(pipeline.answer(delivered.get(1).id, crumb("redacted")));
        assertEquals(Collections.singletonList(null), recorder.calls);

        recorder = new Recorder();
        original = new FakeCrumb();
        pipeline.ask(original, recorder);
        runPosted();
        final Map<String, Object> bad = new HashMap<>();
        bad.put("k", new Object());
        assertTrue(pipeline.answer(delivered.get(2).id, new BreadcrumbFilterPipeline.Crumb(
                "http", "info", "m", "default", bad)));
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void aCrumbThatCannotBeDescribedDropsWithoutAsking() {
        pipeline.setEnabled(owner, true);
        Recorder recorder = new Recorder();
        FakeCrumb crumb = new FakeCrumb();
        crumb.level = null;
        pipeline.ask(crumb, recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);

        recorder = new Recorder();
        crumb = new FakeCrumb();
        crumb.data = new HashMap<>();
        crumb.data.put("when", new java.util.Date());
        pipeline.ask(crumb, recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);

        recorder = new Recorder();
        crumb = new FakeCrumb();
        crumb.category = null;
        pipeline.ask(crumb, recorder);
        assertEquals(Collections.singletonList(null), recorder.calls);
        assertTrue(posted.isEmpty());
    }

    /** Shaped like the SDK's BreadcrumbNetworkRequest (v7.7.0): no message, the URL in data. */
    @Test
    public void anSdkMadeCrumbWithoutAMessageReachesDartAndARedactedUrlSticks() {
        pipeline.setEnabled(owner, true);
        final FakeCrumb original = new FakeCrumb();
        original.type = "http";
        original.message = null;
        original.data = new LinkedHashMap<>();
        original.data.put("url", "https://x.test/?token=abc");
        original.data.put("method", "GET");
        original.data.put("mechanism", "okhttp");
        original.data.put("body_size", 12);
        final Recorder recorder = new Recorder();
        pipeline.ask(original, recorder);
        runPosted();
        assertEquals(1, delivered.size());
        assertNull(delivered.get(0).crumb.message);
        assertEquals("https://x.test/?token=abc", delivered.get(0).crumb.data.get("url"));

        final Map<String, Object> redacted = new LinkedHashMap<>(delivered.get(0).crumb.data);
        redacted.put("url", "https://x.test/");
        assertTrue(pipeline.answer(delivered.get(0).id, new BreadcrumbFilterPipeline.Crumb(
                "http", "info", null, "http", redacted)));
        assertEquals(1, recorder.calls.size());
        assertSame(original, recorder.calls.get(0));
        assertNull(original.message);
        assertEquals("https://x.test/", original.data.get("url"));
    }

    @Test
    public void dataIsCopiedToWhatTheCodecCarries() {
        final FakeCrumb crumb = new FakeCrumb();
        crumb.data = new LinkedHashMap<>();
        crumb.data.put("i", 3);
        crumb.data.put("f", 1.5f);
        crumb.data.put("list", java.util.Arrays.asList("a", 2, null));
        crumb.data.put("nested", Collections.singletonMap("ok", true));
        final BreadcrumbFilterPipeline.Crumb snapshot = BreadcrumbFilterPipeline.snapshot(crumb);
        assertNotNull(snapshot);
        assertEquals(3L, snapshot.data.get("i"));
        assertEquals(1.5d, snapshot.data.get("f"));
        assertEquals(java.util.Arrays.asList("a", 2L, null), snapshot.data.get("list"));
    }

    @Test
    public void dataNestedTooDeepIsRefused() {
        final Map<String, Object> cyclic = new HashMap<>();
        cyclic.put("self", cyclic);
        final FakeCrumb crumb = new FakeCrumb();
        crumb.data = cyclic;
        assertNull(BreadcrumbFilterPipeline.snapshot(crumb));
    }

    @Test
    public void aFullQueueDropsTheNextCrumb() {
        pipeline.setEnabled(owner, true);
        for (int i = 0; i < BreadcrumbFilterPipeline.MAX_PENDING; i++) {
            pipeline.ask(new FakeCrumb(), new Recorder());
        }
        final Recorder extra = new Recorder();
        pipeline.ask(new FakeCrumb(), extra);
        assertEquals(Collections.singletonList(null), extra.calls);
    }

    @Test
    public void detachingDropsOpenQuestionsButKeepsTheSdkFilterInstalled() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        pipeline.detach(owner);
        assertEquals(Collections.singletonList(null), recorder.calls);
        assertTrue("fail closed: still installed", pipeline.isInstalled());
        final Recorder after = new Recorder();
        pipeline.ask(new FakeCrumb(), after);
        assertEquals(Collections.singletonList(null), after.calls);
    }

    @Test
    public void disablingDropsThatEnginesOpenQuestions() {
        pipeline.setEnabled(owner, true);
        final Recorder recorder = new Recorder();
        pipeline.ask(new FakeCrumb(), recorder);
        runPosted();
        pipeline.setEnabled(owner, false);
        assertEquals(Collections.singletonList(null), recorder.calls);
    }

    @Test
    public void theSdkFilterIsTheOneInstalled() {
        pipeline.setEnabled(owner, true);
        final EventFilter<?> filter = (EventFilter<?>) installs.get(0);
        assertNotNull(filter);
    }

    @Test
    public void levelsHaveTheirNames() {
        assertEquals("debug", BreadcrumbFilterPipeline.levelName(Breadcrumb.Level.DEBUG));
        assertEquals("fatal", BreadcrumbFilterPipeline.levelName(Breadcrumb.Level.FATAL));
        assertNull(BreadcrumbFilterPipeline.levelName(null));
    }
}

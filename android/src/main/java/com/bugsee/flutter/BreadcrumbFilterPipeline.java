package com.bugsee.flutter;

import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.bugsee.library.Bugsee;
import com.bugsee.library.contracts.common.Callback1;
import com.bugsee.library.contracts.exchange.Breadcrumb;
import com.bugsee.library.contracts.exchange.EventFilter;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicLong;

/**
 * The app's breadcrumb filter, as a round trip into Dart (opt-in: {@code Bugsee.setBreadcrumbFilter}).
 *
 * <p>Installed with {@code Bugsee.setBreadcrumbFilter} only while a Dart filter is set. The SDK
 * lends a POOLED crumb to {@link EventFilter#filter} and has no timeout of its own for this filter:
 * a crumb whose callback is never run is not recorded and its pool entry is never recycled
 * (a crumb answered {@code null} is not recycled either, SDK-side, not undoable from here). So this
 * class always answers, and always before {@link #DEADLINE_MS}.
 *
 * <h3>Fail closed</h3>
 * Every failure answers {@code null}, which drops the crumb: no engine attached or none with a
 * filter, a crumb that cannot be described to Dart (a level that has no name, data the codec cannot
 * carry), a full queue ({@link #MAX_PENDING}), the platform thread refusing the post, an error reply
 * (Dart not listening), a Dart answer that is not a valid crumb or does not stick when written back,
 * the deadline, an engine detaching, an error in here. The ORIGINAL crumb is never passed back after a
 * failure: it holds exactly what the filter exists to redact.
 *
 * <h3>Never blocks</h3>
 * The SDK calls the filter on whichever thread added the crumb (the platform thread among them) and
 * Dart's reply is delivered by the platform thread, so a wait could deadlock. {@link #ask} only
 * registers the request, arms the deadline, posts to the platform thread and RETURNS; the SDK's
 * callback runs later, from Dart's answer, the deadline or a failure, whichever is first, exactly once
 * (the request is removed from the table by whoever answers).
 *
 * <p>Process-wide, like {@link ReportHandlerPipeline}: the wrapper object that calls in is replaced
 * when Dart refines the identity, and engines come and go. Once installed, the SDK's filter stays
 * until a Dart {@code setBreadcrumbFilter(null)} removes it (when no other engine has one): while an
 * engine is gone or restarting, crumbs are dropped, not recorded unfiltered.
 */
final class BreadcrumbFilterPipeline {

    private static final String TAG = FlutterWrapperInitProvider.TAG;

    /**
     * How long Dart gets to answer one crumb before it is dropped. Inside the iOS SDK's own 10 s
     * (the same value is in {@code BGSFlutterBreadcrumbFilter.m}; Dart's own, shorter, is
     * {@code breadcrumbFilterDartDeadline}); {@code test/breadcrumb_filter_drift_test.dart} compares them.
     */
    static final long DEADLINE_MS = 9_000L;

    /** Questions outstanding at once; one more is dropped, so memory and the SDK's pool stay bounded. */
    static final int MAX_PENDING = 32;

    /** Nesting of a crumb's data that is still copied; deeper (or cyclic) data is dropped. */
    static final int MAX_DEPTH = 16;

    /** A crumb as it crosses to and from Dart. */
    static final class Crumb {
        @NonNull final String category;
        @NonNull final String level;
        /** Null on a crumb the SDK made without a message (its own http, UI and system crumbs). */
        @Nullable final String message;
        @NonNull final String type;
        @Nullable final Map<String, Object> data;

        Crumb(
                @NonNull final String category,
                @NonNull final String level,
                @Nullable final String message,
                @NonNull final String type,
                @Nullable final Map<String, Object> data
        ) {
            this.category = category;
            this.level = level;
            this.message = message;
            this.type = type;
            this.data = data;
        }
    }

    /** What reaches Dart for one crumb. */
    static final class Request {
        @NonNull final String id;
        @NonNull final Crumb crumb;

        Request(@NonNull final String id, @NonNull final Crumb crumb) {
            this.id = id;
            this.crumb = crumb;
        }
    }

    /** Sends a request to one engine's Dart isolate. Runs on the platform thread. */
    interface Sink {
        /** @param unreachable run it when Dart cannot be reached (an error reply). */
        void deliver(@NonNull Request request, @NonNull Runnable unreachable);
    }

    /** The call that installs (or, with null, removes) the SDK's filter. */
    interface Installer {
        void install(@Nullable EventFilter<Breadcrumb> filter);
    }

    private static final class Registration {
        final Object owner;
        final Sink sink;
        volatile boolean enabled;

        Registration(final Object owner, final Sink sink) {
            this.owner = owner;
            this.sink = sink;
        }
    }

    private static final class Pending {
        final String id;
        final Breadcrumb crumb;
        final Callback1<Breadcrumb> callback;
        final Object owner;
        final long expiresAtMs;
        volatile ReportHandlerPipeline.Cancellable timer;

        Pending(
                final String id,
                final Breadcrumb crumb,
                final Callback1<Breadcrumb> callback,
                final Object owner,
                final long expiresAtMs
        ) {
            this.id = id;
            this.crumb = crumb;
            this.callback = callback;
            this.owner = owner;
            this.expiresAtMs = expiresAtMs;
        }
    }

    private static final class Holder {
        static final BreadcrumbFilterPipeline INSTANCE = new BreadcrumbFilterPipeline(
                new ReportHandlerPipeline.DaemonScheduler(),
                new ReportHandlerPipeline.MainThread(),
                () -> System.nanoTime() / 1_000_000L,
                Bugsee::setBreadcrumbFilter);
    }

    @NonNull
    static BreadcrumbFilterPipeline shared() {
        return Holder.INSTANCE;
    }

    private final ReportHandlerPipeline.Scheduler scheduler;
    private final ReportHandlerPipeline.PlatformThread platform;
    private final ReportHandlerPipeline.Clock clock;
    private final Installer installer;
    /** Most recently attached first. */
    private final List<Registration> registrations = new CopyOnWriteArrayList<>();
    private final Map<String, Pending> pending = new ConcurrentHashMap<>();
    private final java.util.concurrent.atomic.AtomicBoolean fullWarned = new java.util.concurrent.atomic.AtomicBoolean();
    private final AtomicLong counter = new AtomicLong();
    private final Object lock = new Object();
    private volatile boolean installed;

    BreadcrumbFilterPipeline(
            @NonNull final ReportHandlerPipeline.Scheduler scheduler,
            @NonNull final ReportHandlerPipeline.PlatformThread platform,
            @NonNull final ReportHandlerPipeline.Clock clock,
            @NonNull final Installer installer
    ) {
        this.scheduler = scheduler;
        this.platform = platform;
        this.clock = clock;
        this.installer = installer;
    }

    /** Whether the SDK's filter is installed by us. */
    boolean isInstalled() {
        return installed;
    }

    /** Attaches one engine's Dart end. It has no filter until {@link #setEnabled}. */
    void attach(@NonNull final Object owner, @NonNull final Sink sink) {
        detach(owner);
        registrations.add(0, new Registration(owner, sink));
    }

    /**
     * The engine is gone: its questions are answered (dropped) now. The SDK's filter stays installed
     * (see the class comment).
     */
    void detach(@NonNull final Object owner) {
        for (final Registration r : registrations) {
            if (r.owner == owner) {
                registrations.remove(r);
            }
        }
        dropOwned(owner);
    }

    /**
     * Whether the Dart isolate of {@code owner} has a filter. {@code true} installs the SDK's filter
     * if it is not; {@code false} drops this engine's open questions and removes the SDK's filter
     * when no engine has one left. An SDK that refuses throws, and nothing changed.
     */
    void setEnabled(@NonNull final Object owner, final boolean enabled) {
        synchronized (lock) {
            Registration mine = null;
            for (final Registration r : registrations) {
                if (r.owner == owner) {
                    mine = r;
                }
            }
            if (mine == null) {
                return;
            }
            if (enabled) {
                if (!installed) {
                    installer.install(filter);
                    installed = true;
                }
                mine.enabled = true;
                return;
            }
            mine.enabled = false;
            dropOwned(owner);
            if (installed && !anyEnabled()) {
                installer.install(null);
                installed = false;
            }
        }
    }

    private boolean anyEnabled() {
        for (final Registration r : registrations) {
            if (r.enabled) {
                return true;
            }
        }
        return false;
    }

    private final EventFilter<Breadcrumb> filter = new EventFilter<Breadcrumb>() {
        @Override
        public void filter(@NonNull final Breadcrumb event, @NonNull final Callback1<Breadcrumb> callback) {
            ask(event, callback);
        }
    };

    /** The SDK's entry point. Returns promptly on every path and never throws. */
    void ask(@NonNull final Breadcrumb crumb, @NonNull final Callback1<Breadcrumb> callback) {
        try {
            askUnsafe(crumb, callback);
        } catch (final Throwable e) {
            // The SDK rethrows a filter exception: drop the crumb instead.
            drop(callback);
        }
    }

    private void askUnsafe(final Breadcrumb crumb, final Callback1<Breadcrumb> callback) {
        Registration target = null;
        for (final Registration r : registrations) {
            if (r.enabled) {
                target = r;
                break;
            }
        }
        if (target != null && pending.size() >= MAX_PENDING && fullWarned.compareAndSet(false, true)) {
            // Once per process, no crumb content: a slow filter makes the crumbs beyond the cap drop.
            Log.w(TAG, "breadcrumb filter: " + MAX_PENDING + " crumbs are waiting for the Dart filter; the rest are dropped");
        }
        if (target == null || pending.size() >= MAX_PENDING) {
            drop(callback);
            return;
        }
        final Crumb snapshot = snapshot(crumb);
        if (snapshot == null) {
            drop(callback);
            return;
        }
        final String id = Long.toString(counter.incrementAndGet());
        final Pending item = new Pending(id, crumb, callback, target.owner,
                clock.nowMs() + DEADLINE_MS);
        pending.put(id, item);
        try {
            item.timer = scheduler.schedule(() -> fail(id), DEADLINE_MS);
            final Request request = new Request(id, snapshot);
            final Sink sink = target.sink;
            final boolean posted = platform.post(() -> {
                try {
                    sink.deliver(request, () -> fail(id));
                } catch (final Throwable e) {
                    fail(id);
                }
            });
            if (!posted) {
                fail(id);
            }
        } catch (final Throwable e) {
            fail(id);
        }
    }

    /** Dart's answer. Returns whether the question was still open. Runs on the platform thread. */
    boolean answer(@NonNull final String id, @Nullable final Crumb crumb) {
        final Pending item = pending.remove(id);
        if (item == null) {
            return false;
        }
        cancel(item);
        if (crumb == null || clock.nowMs() - item.expiresAtMs >= 0) {
            drop(item.callback);
            return true;
        }
        boolean stuck;
        try {
            stuck = apply(item.crumb, crumb);
        } catch (final Throwable e) {
            stuck = false;
        }
        if (!stuck) {
            drop(item.callback);
            return true;
        }
        try {
            item.callback.run(item.crumb);
        } catch (final Throwable ignored) {
            // The SDK already treats a throw from its callback as a drop.
        }
        return true;
    }

    /** A failure or the deadline: drop the crumb, if nobody answered it yet. */
    private void fail(final String id) {
        final Pending item = pending.remove(id);
        if (item != null) {
            cancel(item);
            drop(item.callback);
        }
    }

    private void dropOwned(final Object owner) {
        for (final Pending item : pending.values()) {
            if (item.owner == owner && pending.remove(item.id, item)) {
                cancel(item);
                drop(item.callback);
            }
        }
    }

    private static void cancel(final Pending item) {
        final ReportHandlerPipeline.Cancellable timer = item.timer;
        if (timer == null) {
            return;
        }
        try {
            timer.cancel();
        } catch (final Throwable ignored) {
            // A timer that cannot be cancelled finds nothing pending.
        }
    }

    private static void drop(final Callback1<Breadcrumb> callback) {
        try {
            callback.run(null);
        } catch (final Throwable e) {
            Log.w(TAG, "breadcrumb filter: the SDK's callback threw " + e.getClass().getName());
        }
    }

    // ---- the crumb, to and from the wire ------------------------------------------------------

    /** The wire name of a level, or null. Android's own values are debug 1 .. fatal 5. */
    @Nullable
    static String levelName(@Nullable final Breadcrumb.Level level) {
        if (level == Breadcrumb.Level.DEBUG) {
            return "debug";
        }
        if (level == Breadcrumb.Level.INFO) {
            return "info";
        }
        if (level == Breadcrumb.Level.WARNING) {
            return "warning";
        }
        if (level == Breadcrumb.Level.ERROR) {
            return "error";
        }
        if (level == Breadcrumb.Level.FATAL) {
            return "fatal";
        }
        return null;
    }

    /** The crumb as Dart is told of it, or null when it cannot be described (it is then dropped). */
    @Nullable
    static Crumb snapshot(@NonNull final Breadcrumb crumb) {
        final String category = crumb.getCategory();
        final String level = levelName(crumb.getLevel());
        final String message = crumb.getMessage();
        final String type = crumb.getType();
        if (category == null || level == null || type == null) {
            return null;
        }
        Map<String, Object> data = null;
        final Map<String, Object> raw = crumb.getData();
        if (raw != null) {
            data = copyMap(raw, 0);
            if (data == null) {
                return null;
            }
        }
        return new Crumb(category, level, message, type, data);
    }

    private static final Object NOT_CARRIED = new Object();

    /** A copy holding only what the standard codec carries, or null when anything else is in it. */
    @Nullable
    static Map<String, Object> copyMap(@NonNull final Map<?, ?> source, final int depth) {
        if (depth >= MAX_DEPTH) {
            return null;
        }
        final Map<String, Object> copy = new LinkedHashMap<>();
        for (final Map.Entry<?, ?> entry : source.entrySet()) {
            if (!(entry.getKey() instanceof String)) {
                return null;
            }
            final Object value = copyValue(entry.getValue(), depth + 1);
            if (value == NOT_CARRIED) {
                return null;
            }
            copy.put((String) entry.getKey(), value);
        }
        return copy;
    }

    @Nullable
    private static Object copyValue(@Nullable final Object value, final int depth) {
        if (value == null || value instanceof Boolean || value instanceof String
                || value instanceof Long || value instanceof Double) {
            return value;
        }
        if (value instanceof Integer || value instanceof Short || value instanceof Byte) {
            return ((Number) value).longValue();
        }
        if (value instanceof Float) {
            return ((Number) value).doubleValue();
        }
        if (value instanceof Map) {
            final Map<String, Object> map = copyMap((Map<?, ?>) value, depth);
            return map == null ? NOT_CARRIED : map;
        }
        if (value instanceof Iterable) {
            if (depth >= MAX_DEPTH) {
                return NOT_CARRIED;
            }
            final List<Object> list = new ArrayList<>();
            for (final Object item : (Iterable<?>) value) {
                final Object copy = copyValue(item, depth + 1);
                if (copy == NOT_CARRIED) {
                    return NOT_CARRIED;
                }
                list.add(copy);
            }
            return list;
        }
        return NOT_CARRIED;
    }

    /**
     * Writes Dart's answer onto the crumb the SDK lent and reads every field back. Returns whether
     * all of it stuck; anything less drops the crumb (a half-edited one would keep what was not
     * redacted).
     */
    private static boolean apply(@NonNull final Breadcrumb target, @NonNull final Crumb answer) {
        final Breadcrumb.Level level = FacadeOps.breadcrumbLevel(answer.level);
        if (level == null) {
            return false;
        }
        final Map<String, Object> data;
        if (answer.data == null) {
            data = null;
        } else {
            data = copyMap(answer.data, 0);
            if (data == null) {
                return false;
            }
        }
        target.setCategory(answer.category);
        target.setLevel(level);
        target.setMessage(answer.message);
        target.setType(answer.type);
        target.setData(data);
        if (!answer.category.equals(target.getCategory())
                || level != target.getLevel()
                || !Objects.equals(answer.message == null ? "" : answer.message,
                        target.getMessage() == null ? "" : target.getMessage())
                || !answer.type.equals(target.getType())) {
            return false;
        }
        final Map<String, Object> stored = target.getData();
        // A missing and an empty map are the same answer (the SDK may normalise one to the other).
        final boolean storedEmpty = stored == null || stored.isEmpty();
        return data == null || data.isEmpty() ? storedEmpty : stored != null && stored.equals(data);
    }
}

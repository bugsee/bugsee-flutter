package com.bugsee.flutter;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.bugsee.library.Bugsee;
import com.bugsee.library.contracts.lifecycle.BugseeStatus;
import com.bugsee.library.contracts.options.ReportOptions;

import java.util.HashMap;
import java.util.Map;

/** The real Android SDK behind {@link ExceptionOps.Sdk}: one SDK call each, nothing decided here. */
final class BugseeExceptionSdk implements ExceptionOps.Sdk {

    @Override
    public boolean isLaunchedOrLaunching() {
        final BugseeStatus status = Bugsee.getStatus();
        return status == BugseeStatus.Launching || status == BugseeStatus.Launched;
    }

    @Override
    public void logException(
            @NonNull final Throwable throwable,
            @Nullable final String domain,
            final int skipFrames,
            final boolean videoIncluded
    ) {
        if (videoIncluded) {
            Bugsee.logException(throwable, domain, skipFrames);
            return;
        }
        // 7.7.0 per-call options: the video of this error report is left out.
        final Map<String, Object> options = new HashMap<>(4);
        if (domain != null) {
            options.put(ReportOptions.Domain, domain);
        }
        options.put(ReportOptions.SkipFrames, Math.max(0, skipFrames));
        options.put(ReportOptions.VideoIncluded, Boolean.FALSE);
        Bugsee.logException(throwable, options);
    }

    @Override
    public void logUnhandledException(@NonNull final Throwable throwable, @Nullable final Map<String, Object> options) {
        Bugsee.logUnhandledException(throwable, options);
    }
}

package com.siper_studios.raise_your_pets.server.ServerScriptService.Services;

import java.time.Duration;
import java.time.Instant;

public class TimeService {

    private static final TimeService INSTANCE = new TimeService();

    public Instant startTime;
    public Instant pauseTime;
    public boolean isPaused = false;
    public long pausedDurationMillis = 0;

    // Make constructor public instead of private
    public TimeService() {
        reset();
    }

    public static TimeService getInstance() {
        return INSTANCE;
    }

    public void reset() {
        this.startTime = Instant.now();
        this.pauseTime = null;
        this.isPaused = false;
        this.pausedDurationMillis = 0;
    }

    public void pause() {
        if (!isPaused) {
            this.pauseTime = Instant.now();
            this.isPaused = true;
        }
    }

    public void resume() {
        if (isPaused && pauseTime != null) {
            pausedDurationMillis += Duration.between(pauseTime, Instant.now()).toMillis();
            this.pauseTime = null;
            this.isPaused = false;
        }
    }

    public long getElapsedMillis() {
        if (startTime == null) return 0;

        Instant now = Instant.now();
        long total = Duration.between(startTime, now).toMillis();

        if (isPaused && pauseTime != null) {
            total -= Duration.between(pauseTime, now).toMillis();
        }

        return total - pausedDurationMillis;
    }

    public double getElapsedSeconds() {
        return getElapsedMillis() / 1000.0;
    }

    public String getFormattedTime() {
        long seconds = getElapsedMillis() / 1000;
        long hours = seconds / 3600;
        long minutes = (seconds % 3600) / 60;
        long secs = seconds % 60;

        return String.format("%02d:%02d:%02d", hours, minutes, secs);
    }

    public String getFormattedTimeWithMillis() {
        long millis = getElapsedMillis();
        long seconds = millis / 1000;
        long hours = seconds / 3600;
        long minutes = (seconds % 3600) / 60;
        long secs = seconds % 60;
        long ms = millis % 1000;

        return String.format("%02d:%02d:%02d.%03d", hours, minutes, secs, ms);
    }

    public boolean isPaused() {
        return isPaused;
    }
}
---
trigger: always_on
description: Low-energy battery budget and 120fps scroll stability rules for IBatYou!
---

# IBatYou! Energy Efficiency & Scroll Stability Checklist

Whenever modifying `IBatYou!`, you MUST verify and uphold these rules:

1. **Zero MainActor Blocking**: Never run IOKit, `libproc` (`proc_pid_rusage`), or SQLite queries/writes on `@MainActor`. Keep all sampling and DB queries on the background `TelemetryWorker` actor.
2. **Visibility-Aware Throttling**:
   - When both the Menu Bar Popover and Dashboard window are closed/occluded (`!isPopoverVisible && !isDashboardVisible`), run ZERO chart/summary `SELECT` queries and throttle full process sampling to >= 10s (relying on monotonic cumulative kernel counters `ri_user_time` / `ri_energy_nj` so zero energy is missed).
   - When Dashboard is visible, only query data needed for the currently selected `DashboardSection`.
3. **Scroll Stability (120fps ProMotion)**:
   - Never use `.chartXSelection` drag gestures inside a `ScrollView` (it steals two-finger trackpad vertical scrolling); use `.chartOverlay` + `.onContinuousHover` instead.
   - Isolate hover indicator overlays from static `Chart` mark views so mouse movement never re-tessellates chart geometry.
   - Never put `GeometryReader` inside `LazyVStack` list rows; keep row views lightweight and cap chart vertex counts (`<= 600` points via peak-preserving decimation, never smoothing spikes).
4. **Verify Overhead**: After edits, run tests, check previews, and ensure background CPU overhead stays minimal (< 0.5% CPU).
